# MessagingProvider library: state map (fields)

Written by FieldsMap, read-only scan. Repo `C:\Users\olek2\Desktop\fireplace`, branch master, HEAD `20abf630`. Tools: `tools/fields_scan.py`, `tools/gen_fields.py`, `tools/gen_md.py`, `tools/meta.py`.

Path shorthand: `MAIN` = `frontend/lib/providers/messaging_provider.dart`; `X:LINE` = `frontend/lib/providers/messaging/messaging_provider.X.dart:LINE` (e.g. `box_pump:84`). Anything else is a full path.

## Summary

Numbers (commands in "Commands used"): **94 fields** in `class MessagingProvider` = 92 instance + 2 `static` (`_tempIdSeq` MAIN:422, `_tempIdMint` MAIN:427); 1 library-level `final` (`_boxReadEpochKey` MAIN:147) + 16 `const`; 2 stateful helper classes (`CalmHold` box:651, `_BoxActionRetry` box_actions:93). 1001 field use sites mapped (364 writes, 637 reads). Categories: a injected dependency 20, b UI-visible 11, c flow-internal 21, d lock/latch/in-flight/epoch/timer 33, e cache 3, f test seam 6. 14 hub fields, 39 single-file cluster fields, 41 fields not reset by `clearAll`.

Findings for someone about to split the class:
1. **33 of 94 fields are concurrency control, not data** (latches, in-flight sets, an epoch, timers). 10 of them are not in `clearAll`: `_boxInFlight`, `_announcingOwnList`, `_crossingsInFlight`, `_announcingProfile`, `_profileAnnounceAgain`, `_syncingProfile`, `_profileSyncAgain`, `_boxOwedFlushing`, `_pingEffectConsumerDisposed`, `_isDisposed`. The in-flight ones are released by their own `finally` (lines in "Not reset by clearAll").
2. **Hubs (14 fields in >= 5 part files).** Dependencies: `_encryptionProvider` (23 parts, 98 sites), `_currentUserId` (21 parts, 105 sites), `_conversationsProvider` (17 parts, 78 sites), `boxOutbox` (16 parts, 30 sites), `boxFriends` (12 parts, 20 sites), `boxFirstContact` (6 parts, 11 sites), `onBoxContactsChanged` (5 parts, 11 sites). State: `_messages` (10 parts, 95 sites), `_conversationCache` (8 parts, 31 sites), `_openConversationId` (7 parts, 12 sites), `_isDisposed` (6 parts, 24 sites), `_boxPaused` (6 parts, 13 sites), `_deletedMessageIds` (6 parts, 12 sites), `_boxUnsaved` (5 parts, 15 sites).
3. **Clusters.** 39 fields are touched by exactly one part file (largest: `box_receipts` 8, `profile` 7, `send` 5, `box_actions` 3), 9 more by one group of parts, 7 by the main file only, 39 are spread over several groups (the hubs and the send ledgers: `_sendTokenByTempId`, `_boxTempIds`, `_boxUnsentTempIds`, `_boxInFlight`, `_ramWaiting`, `_sendNeverGoes`).
4. **`clearAll` (MAIN:1128-1180) resets 53 fields, 41 not** (by category: a 18, b 3, c 5, d 10, f 5). Not explained by any comment: `boxAlive` and the callbacks `lookupHandle`, `onBoxContactsChanged`, `onBoxFriendshipMade`, `onBoxFriendshipEnded` are set by `ConnectionProvider` (`connection_provider.dart:614`, `:699-702`) and never nulled, while `_unwireBox` (`connection/connection_provider.box.dart:208-216`) nulls the other six box references; `_openConversationId` is reset only by `clearMessages` (MAIN:1184); the counters `_boxSendSeq`, `_boxActionSendSeq` survive while the maps keyed against them are cleared; `isRecordingVoice` has no reset.
5. **`onConnect(false)` resets 16 fewer fields than `clearAll`, but app code always runs `clearAll` first**: `connection_provider.dart:364` then `:375` (the only lib caller of `onConnect`). The two reset lists are separate hand-written code; only tests can see the difference.
6. **`clearAll` also deletes persisted data**: MAIN:1161-1163 calls `clearBoxUnsent` for the signed-out user. It is not a pure field reset.
7. **Mutation through aliases.** `_conversationCache` rows are changed through a local (history:62, actions:195, box_actions:775); `_calmHolds` and `_boxActionRetries` hold mutable objects changed in place (box:439,480,517; box_actions:306-443). Getter `messages` (MAIN:692) returns the live `_messages` list to 9 non-test lib sites (`MessageModel` itself has only `final` fields).
8. **Reset logic lives in 4 hand-written lists** (`clearAll`, `onConnect` fresh, `onConnect` reconnect, `dispose`/`onDisconnect`) plus 5 helpers: `_clearPumpState` MAIN:284, `_cancelBoxVoiceTimers` box_receipts:350, `_cancelBoxOwedTimer` box_receipts:98, `_cancelDelayedRetryIfAny` send:1023, `_dropBoxActionRetries` box_actions:441.
9. **Injection.** 20 fields in category a; 2 of them are built by the class itself (`_api` MAIN:155, `_incomingSound` MAIN:661). App injectors: `ConversationsScreen.initState` (`conversations_screen.dart:282-283,290`), `ConnectionProvider.connect` (`connection_provider.dart:376-377, 602-614, 633, 699-702`), `ChatInputBar` (`chat_input_bar.dart:172`, null at `:196`).
10. **Doc drift**: 3 doc lines name code that moved or is gone (section "Doc drift").


## Count reconciliation

- Instance + static fields of `class MessagingProvider` (MAIN:151-1227): **94** = 92 instance + 2 `static` (`_tempIdSeq` MAIN:422, `_tempIdMint` MAIN:427). Declared by `fields_scan.py` (comment/string-masked, brace-depth parser: depth-1 members of the class that have no parameter list and either end in `;` or have `=` before any `(`).
- Independent check: `sed -n '151,1227p' MAIN | grep -nE '^  [^ /@})]' | grep -E '(;|=)$' | grep -vE '=>| get '` returns **92** lines (first lines of declarations ending in `;` or `=`). All 92 are in the parser list. The parser has 2 more, each explained: `_boxLists` (MAIN:338, a `late final ... = BoxDeviceListRefresh(` that ends in `(`) and `receiptsAndTyping` (MAIN:614, `= () => false;` is dropped by the `=>` filter). 92 + 2 = 94.
- Manual corrections the parser needed (fixed in the script, now agreeing): `_ramWaiting` (MAIN:253) has a record type with `{...}` inside `Map<String, ({int conversationId, int at})>`; members whose header spans many lines (`Future<({...})> _sealBoxFrames`, box_send:507) were mis-named until the header window was widened.
- Getters, setters and methods in the class are not fields: `messages`, `replyingToMessage`, `editingMessage`, `showPingEffect`, `currentUserId`, `boxActionFailures`, `isDisposed` (MAIN:1205, over `_isDisposed` MAIN:1206), `_effectiveActiveConversationId` (MAIN:176), `loadedMessagesForTest`, `incomingSoundRequestsForTest` (over `_incomingSound.requests`).
- Library-level top-level variables: **1** mutable-looking: `final Object _boxReadEpochKey = Object();` (MAIN:147; a zone key, never reassigned). **16** `const` (5 labels MAIN:114-127, `_boxActionRetryDelays`/`_boxActionRetryLife` box_actions:67,76, `_boxCountdownFromKey`/`_boxTickKey` box_local_rows:10,16, six `Duration`s box_receipts:9-28, `kBoxResendCap` box_resend:7). Command: scan of column-0 declarations with `=` in all 27 files (`fields_scan.py` JSON key `toplevel`, 17 rows). Extension `static` members: `_byWaitingOrder` box_pump:222, `_boxPending` first_contact:25, `_boxChatOf` first_contact:34 (methods), `_profileOwedFor` profile:143 (`static const`): no mutable static in any part.
- Stateful helper classes in parts: **2** (`CalmHold` box:651, `_BoxActionRetry` box_actions:93). `rg -n "^(abstract |sealed )?class " frontend/lib/providers/messaging/` finds only these; the rest are `typedef` records (immutable) and enums (see section Helper classes).

## Fields (one row per field, declaration order)

Columns: **cat** a injected dep, b UI-visible, c flow-internal, d lock/latch/in-flight/epoch/timer, e cache, f test seam (exactly one; secondary traits in the last column). **clearAll / fresh / reconn / dispose**: line in MAIN of the statement that resets the field (`via helper` = reset happens inside the named helper, called at that line), or NO. "Fresh" = `onConnect(false)` (MAIN:1044-1087), "reconn" = `onConnect(true)` (MAIN:1088-1114). W/R = number of writer/reader sites in the library (declaration excluded); `nf` = number of distinct files.

| # | field | decl | declaration | doc gist | cat | clearAll | fresh | reconn | dispose | W (nf) | R (nf) | injected by / notes |
|---|---|---|---|---|---|---|---|---|---|---|---|---|
| 1 | `_api` | MAIN:155 | `late final ApiService _api = ApiService(baseUrl: AppConfig.baseUrl);` | no doc; REST client for secret note and link preview | a | NO | NO | NO | NO | 0 (0) | 2 (1) | self-built (late final), not injected |
| 2 | `_mediaCrypto` | MAIN:156 | `MediaCryptoService _mediaCrypto = MediaCryptoService();` | no doc; box attachment encryption service | f | NO | NO | NO | NO | 1 (1) | 1 (1) | self-built MediaCryptoService(); replaceable only by setMediaCryptoForTest (MAIN:159) |
| 3 | `_emit` | MAIN:164 | `void Function(String event, dynamic data)? _emit;` | callback to emit socket events, set by wiring layer | a | NO | NO | NO | NO | 1 (1) | 2 (1) | setEmitCallback <- connection_provider.dart:633 |
| 4 | `_encryptionProvider` | MAIN:167 | `EncryptionProvider? _encryptionProvider;` | cross-provider reference set by wiring layer | a | NO | NO | NO | NO | 1 (1) | 97 (24) | setEncryptionProvider <- conversations_screen.dart:282 |
| 5 | `_conversationsProvider` | MAIN:168 | `ConversationsProvider? _conversationsProvider;` | cross-provider reference set by wiring layer | a | NO | NO | NO | NO | 1 (1) | 77 (18) | setConversationsProvider <- conversations_screen.dart:283 |
| 6 | `_tokenForReconnect` | MAIN:171 | `String? _tokenForReconnect;` | auth token for REST calls (media upload, link preview) | a | 1177 | NO | NO | NO | 2 (1) | 3 (1) | setToken <- connection_provider.dart:377, connection_provider.lifecycle.dart:133 |
| 7 | `_currentUserId` | MAIN:173 | `int? _currentUserId;` | no doc; signed-in user id | a | 1176 | NO | NO | NO | 2 (1) | 103 (22) | setCurrentUserId <- connection_provider.dart:376; also read by public getter currentUserId (playback_controller.dart:172) |
| 8 | `_activeConversationIdOverrideForTest` | MAIN:181 | `int? _activeConversationIdOverrideForTest;` | test-only override for activeConversationId | f | NO | NO | NO | NO | 1 (1) | 1 (1) | setActiveConversationIdForTest (messaging_provider.dart:884), tests only |
| 9 | `_delayedRetryTimer` | MAIN:187 | `Timer? _delayedRetryTimer;` | single delayed retry for a failed message after a timeout | d | 1172 via _cancelDelayedRetryIfAny | 1087 via _cancelDelayedRetryIfAny | 1111 via _cancelDelayedRetryIfAny | 1216 via onDisconnect | 7 (1) | 0 (0) |  |
| 10 | `_delayedRetryTempId` | MAIN:188 | `String? _delayedRetryTempId;` | tempId the delayed-retry timer will retry | d | 1172 via _cancelDelayedRetryIfAny | 1087 via _cancelDelayedRetryIfAny | 1111 via _cancelDelayedRetryIfAny | 1216 via onDisconnect | 4 (1) | 2 (1) |  |
| 11 | `_identityResetRebuildNotified` | MAIN:191 | `final Set<int> _identityResetRebuildNotified = {};` | peers already told to re-key after identity reset, once per session | d | 1144 | 1074 | NO | NO | 3 (2) | 0 (0) |  |
| 12 | `_rebuildRequestedPeers` | MAIN:197 | `final Set<int> _rebuildRequestedPeers = {};` | peers already sent requestSessionRebuild; stops SESSION_RESET loop | d | 1145 | 1075 | NO | NO | 4 (3) | 0 (0) |  |
| 13 | `_emittedSendTempIds` | MAIN:203 | `final Set<String> _emittedSendTempIds = {};` | tempIds whose send attempt runs or went out; blocks double ratchet advance | d | 1153 | 1058 | 1103 | NO | 5 (2) | 2 (1) |  |
| 14 | `_identityRefusedSendTempIds` | MAIN:214 | `final Set<String> _identityRefusedSendTempIds = {};` | tempIds whose last send the account-anchor gate refused | b | 1154 | 1059 | 1104 | NO | 6 (2) | 1 (1) | public sendRefusedForIdentity <- failed_send_retry.dart:59 |
| 15 | `_pumping` | MAIN:244 | `final Set<(int, int)> _pumping = {};` | friends whose send pump runs now | d | 1155 via _clearPumpState | NO | NO | NO | 3 (2) | 2 (1) |  |
| 16 | `_pumpAgain` | MAIN:245 | `final Set<(int, int)> _pumpAgain = {};` | friends whose pump was kicked while it ran | d | 1155 via _clearPumpState | NO | NO | NO | 4 (2) | 1 (1) |  |
| 17 | `_pumpOwned` | MAIN:248 | `final Set<String> _pumpOwned = {};` | tempIds the pump is sending now; may not be queued again | d | 1155 via _clearPumpState | NO | NO | NO | 5 (2) | 5 (3) |  |
| 18 | `_ramWaiting` | MAIN:253 | `final Map<String, ({int conversationId, int at})> _ramWaiting = {};` | waiting rows with no record to wait in (RAM-only attachments) | c | 1155 via _clearPumpState | 1062 | NO | NO | 9 (3) | 5 (1) |  |
| 19 | `_sendNeverGoes` | MAIN:257 | `final Set<String> _sendNeverGoes = {};` | tempIds whose last attempt failed for a reason that never passes | c | 1155 via _clearPumpState | 1063 | NO | NO | 9 (5) | 0 (0) |  |
| 20 | `_timerOwed` | MAIN:261 | `final Set<(int, int)> _timerOwed = {};` | friends whose chat timer was refused by the closed gate | c | 1155 via _clearPumpState | NO | NO | NO | 3 (3) | 1 (1) |  |
| 21 | `_userDeletedTempIds` | MAIN:266 | `final Set<String> _userDeletedTempIds = {};` | tempIds deleted in this process; pump must not send them | d | 1155 via _clearPumpState | NO | NO | NO | 2 (2) | 2 (1) |  |
| 22 | `_boxResendDue` | MAIN:275 | `final Map<int, Map<int, int>> _boxResendDue = {};` | friends with a device re-stored under unchanged identity, with _boxSendSeq mark | c | 1155 via _clearPumpState | NO | NO | NO | 4 (3) | 1 (1) |  |
| 23 | `_boxSendSeq` | MAIN:281 | `int _boxSendSeq = 0;` | counts own box sends as they start sealing | c | NO | NO | NO | NO | 1 (1) | 1 (1) |  |
| 24 | `_boxSentSeq` | MAIN:282 | `final Map<String, int> _boxSentSeq = {};` | sequence number each wire id got once a friend device took it | c | 1155 via _clearPumpState | NO | NO | NO | 2 (2) | 1 (1) |  |
| 25 | `_sendTokenByTempId` | MAIN:302 | `final Map<String, String> _sendTokenByTempId = {};` | sendToken (wire id) minted per tempId, reused by retries | c | 1156 | 1064 | 1107 | NO | 8 (4) | 1 (1) |  |
| 26 | `_boxTempIds` | MAIN:308 | `final Set<String> _boxTempIds = {};` | tempIds a box send handed at least one frame to | c | 1157 | 1065 | NO | NO | 7 (4) | 1 (1) |  |
| 27 | `_boxInFlight` | MAIN:312 | `final Set<String> _boxInFlight = {};` | tempIds whose box send is running now | d | NO | NO | NO | NO | 6 (3) | 5 (2) |  |
| 28 | `_boxUnsentTempIds` | MAIN:317 | `final Set<String> _boxUnsentTempIds = {};` | tempIds kept as box messages that did not go out | c | 1158 | 1066 | NO | NO | 9 (5) | 1 (1) |  |
| 29 | `_announcingOwnList` | MAIN:320 | `bool _announcingOwnList = false;` | a revoke announcement is running, one at a time | d | NO | NO | NO | NO | 2 (1) | 1 (1) |  |
| 30 | `_staleViewsAnswered` | MAIN:324 | `final Set<String> _staleViewsAnswered = {};` | peer:device:ownVersion already answered with our list | d | 1167 | 1069 | NO | NO | 4 (2) | 0 (0) |  |
| 31 | `_boxLists` | MAIN:338 | `late final BoxDeviceListRefresh _boxLists = BoxDeviceListRefresh(` | this connect lookups of every device list a box send reads | d | 1166 | 1068 | 1110 | 1218 | 7 (2) | 4 (3) | late final BoxDeviceListRefresh object; state inside the service |
| 32 | `_decryptChainBySender` | MAIN:418 | `final Map<int, Future<void>> _decryptChainBySender = {};` | serializes box reads per sender to keep ratchet order | d | 1143 | NO | NO | NO | 2 (1) | 1 (1) |  |
| 33 | `_tempIdSeq` | MAIN:422 | `static int _tempIdSeq = 0;` | monotonic counter for temporary negative message ids (static) | c | NO | NO | NO | NO | 4 (3) | 0 (0) |  |
| 34 | `_tempIdMint` | MAIN:427 | `static int _tempIdMint = 0;` | per-process counter inside every tempId (static) | c | NO | NO | NO | NO | 1 (1) | 0 (0) |  |
| 35 | `_messages` | MAIN:437 | `List<MessageModel> _messages = [];` | the rows of the open chat, oldest first (via getter) | b | 1129 | 1046 | NO | NO | 39 (10) | 56 (11) | public getter messages <- 9 lib sites (see External users) |
| 36 | `_openConversationId` | MAIN:441 | `int _openConversationId = -1;` | the chat getMessages last opened (-1 none) | c | NO | NO | NO | NO | 2 (2) | 10 (7) |  |
| 37 | `_conversationCache` | MAIN:447 | `final Map<int, List<MessageModel>> _conversationCache = {};` | per-conversation message cache for the current session | e | 1130 | NO | NO | NO | 12 (5) | 19 (9) | exposed via cachedMessagesFor/hasCachedMessages/loadCachedMessages |
| 38 | `_deletedMessageIds` | MAIN:451 | `final Set<int> _deletedMessageIds = {};` | ids deleted on this device or for everyone; blocks re-show | c | 1131 | 1047 | NO | NO | 3 (2) | 9 (5) |  |
| 39 | `_replyingToMessage` | MAIN:454 | `MessageModel? _replyingToMessage;` | message being replied to | b | 1139 | 1055 | 1100 | NO | 11 (4) | 7 (4) | public getter replyingToMessage |
| 40 | `_editingMessage` | MAIN:458 | `MessageModel? _editingMessage;` | message currently being edited; drives composer banner | b | 1140 | 1056 | 1101 | NO | 8 (3) | 4 (3) | public getter editingMessage |
| 41 | `_pendingEdits` | MAIN:463 | `final Map<int, MessageModel> _pendingEdits = {};` | pre-edit row per messageId to restore an untaken box edit | c | 1141 | 1057 | 1102 | NO | 8 (3) | 1 (1) |  |
| 42 | `_showPingEffect` | MAIN:465 | `bool _showPingEffect = false;` | no doc; ping effect flag | b | 1142 | NO | NO | NO | 4 (3) | 1 (1) | public getter showPingEffect <- chat_detail_screen.dart:360 |
| 43 | `_pingEffectFiredIds` | MAIN:472 | `final Set<int> _pingEffectFiredIds = {};` | ids whose ping effect already fired this provider lifetime | d | 1146 | 1078 | NO | NO | 3 (2) | 0 (0) |  |
| 44 | `_boxUnsaved` | MAIN:477 | `final Map<int, MessageModel> _boxUnsaved = {};` | box messages shown whose plaintext record is not yet proven stored | c | 1147 | 1081 | NO | NO | 8 (3) | 7 (5) |  |
| 45 | `_boxSessionEpoch` | MAIN:482 | `int _boxSessionEpoch = 0;` | bumped by clearAll and fresh connect; stale box reads write nothing | d | 1148 | 1082 | NO | NO | 2 (1) | 2 (2) |  |
| 46 | `_boxHeld` | MAIN:489 | `final Map<int, bool> _boxHeld = {};` | friend frames held unread under a foreign identity (plan B3) | c | 1149 | 1083 | NO | NO | 8 (2) | 4 (1) |  |
| 47 | `_calmHolds` | MAIN:493 | `final Map<int, CalmHold> _calmHolds = {};` | friends whose new-key PreKey frame waits calmly for a tap | b | 1150 | 1084 | NO | NO | 14 (2) | 10 (3) | public hasCalmHold/calmHoldState/confirmCalmHold |
| 48 | `boxOutbox` | MAIN:497 | `BoxOutbox? boxOutbox;` | where a message goes: the box; null = no route | a | NO | NO | NO | NO | 0 (0) | 30 (17) | ConnectionProvider cascade connection_provider.dart:602; nulled connection/connection_provider.box.dart:210 |
| 49 | `boxSiblings` | MAIN:502 | `BoxSiblingLink? boxSiblings;` | own devices over the box (sibling queues) | a | NO | NO | NO | NO | 0 (0) | 1 (1) | connection_provider.dart:603; nulled connection_provider.box.dart:211 |
| 50 | `boxAlive` | MAIN:508 | `BoxSiblingAlive? boxAlive;` | when each own sibling was last heard; daily alive; Keep | a | NO | NO | NO | NO | 0 (0) | 7 (1) | connection_provider.dart:614; NEVER nulled by _unwireBox |
| 51 | `boxFriends` | MAIN:514 | `BoxFriendLink? boxFriends;` | friendships moving onto the box; handoff store and onBox | a | NO | NO | NO | NO | 0 (0) | 20 (13) | connection_provider.dart:604; nulled connection_provider.box.dart:212 |
| 52 | `boxFirstContact` | MAIN:519 | `BoxFirstContactLink? boxFirstContact;` | first contact over the box (records and queue) | a | NO | NO | NO | NO | 0 (0) | 11 (6) | connection_provider.dart:605; nulled connection_provider.box.dart:213 |
| 53 | `_crossingsInFlight` | MAIN:523 | `final Map<int, Future<void>> _crossingsInFlight = {};` | peers whose crossing request is being taken as an accept | d | NO | NO | NO | NO | 2 (1) | 2 (2) |  |
| 54 | `lookupHandle` | MAIN:528 | `Future<List<Object?>?> Function(String handle)? lookupHandle;` | one searchUsers of a handle and its raw answer | a | NO | NO | NO | NO | 0 (0) | 2 (2) | connection_provider.dart:699 (friends.lookupHandle); never nulled |
| 55 | `onBoxContactsChanged` | MAIN:532 | `void Function()? onBoxContactsChanged;` | a record made over the box changed | a | NO | NO | NO | NO | 0 (0) | 11 (5) | connection_provider.dart:700; never nulled |
| 56 | `onBoxFriendshipMade` | MAIN:535 | `void Function(int userId, {required bool outgoing})? onBoxFriendshipMade;` | a friendship over the box began | a | NO | NO | NO | NO | 0 (0) | 1 (1) | connection_provider.dart:701; never nulled |
| 57 | `onBoxFriendshipEnded` | MAIN:539 | `void Function(int userId)? onBoxFriendshipEnded;` | a friendship over the box ended from another device | a | NO | NO | NO | NO | 0 (0) | 1 (1) | connection_provider.dart:702; never nulled |
| 58 | `boxMedia` | MAIN:545 | `BoxMediaFetcher? boxMedia;` | this account box attachment copies | a | NO | NO | NO | NO | 0 (0) | 7 (5) | connection_provider.dart:606; nulled connection_provider.box.dart:214 |
| 59 | `profilePhotos` | MAIN:551 | `ProfilePhotos? profilePhotos;` | own and friends profile photos (decision 138) | a | NO | NO | NO | NO | 0 (0) | 10 (3) | connection_provider.dart:608; nulled connection_provider.box.dart:215 |
| 60 | `profilePhotoScaler` | MAIN:557 | `Future<Uint8List?> Function(Uint8List picked) profilePhotoScaler =` | makes picked image the <=256 px JPEG; test seam | f | NO | NO | NO | NO | 0 (0) | 1 (1) | default ProfilePhotoCodec.scale; assigned only in tests |
| 61 | `_announcingProfile` | MAIN:562 | `bool _announcingProfile = false;` | one announcement of own photo runs at a time | d | NO | NO | NO | NO | 2 (1) | 1 (1) |  |
| 62 | `_profileAnnounceAgain` | MAIN:563 | `bool _profileAnnounceAgain = false;` | a change landing meanwhile asks for another pass | d | NO | NO | NO | NO | 2 (1) | 1 (1) |  |
| 63 | `_syncingProfile` | MAIN:566 | `bool _syncingProfile = false;` | a connect weekly/owed-frame pass runs (syncOwnPhoto) | d | NO | NO | NO | NO | 2 (1) | 1 (1) |  |
| 64 | `_profileSyncAgain` | MAIN:567 | `bool _profileSyncAgain = false;` | no doc; another sync pass requested while one runs | d | NO | NO | NO | NO | 2 (1) | 1 (1) |  |
| 65 | `_profileFilesChecked` | MAIN:570 | `bool _profileFilesChecked = false;` | held references missing files were looked for this process | d | 1152 | 1086 | NO | NO | 3 (2) | 1 (1) |  |
| 66 | `_profileSent` | MAIN:575 | `final Set<String> _profileSent = {};` | user:device:rev of profile frames a device box took this process | d | 1151 | 1085 | NO | NO | 3 (2) | 1 (1) |  |
| 67 | `_boxMediaBodies` | MAIN:583 | `final Map<String, _BoxMediaBody> _boxMediaBodies = {};` | box attachments encrypted but not yet uploaded, by tempId | c | 1165 | 1067 | NO | NO | 4 (2) | 3 (3) |  |
| 68 | `_boxActionFailures` | MAIN:587 | `final StreamController<BoxActionFailure> _boxActionFailures =` | box message actions NO device took, for the chat screen | b | NO | NO | NO | 1224 | 2 (2) | 2 (2) | public stream boxActionFailures <- chat_detail_screen.dart:208 |
| 69 | `_boxActionRetries` | MAIN:593 | `final Map<String, _BoxActionRetry> _boxActionRetries = {};` | box actions some device took and some did not, by key | d | 1173 via _dropBoxActionRetries | NO | NO | 1219 via _dropBoxActionRetries | 4 (1) | 4 (1) | holds _BoxActionRetry objects with Timers |
| 70 | `_boxActionSends` | MAIN:597 | `final Map<String, int> _boxActionSends = {};` | newest box action send some device took, per key | c | 1173 via _dropBoxActionRetries | NO | NO | 1219 via _dropBoxActionRetries | 2 (1) | 1 (1) |  |
| 71 | `_boxActionSendSeq` | MAIN:598 | `int _boxActionSendSeq = 0;` | no doc; counter for box action sends | c | NO | NO | NO | NO | 2 (2) | 0 (0) |  |
| 72 | `_boxPaused` | MAIN:602 | `final BoxDevicePause _boxPaused = BoxDevicePause();` | devices whose box queue is full (E93a); probe now and then | c | 1174 | NO | NO | 1220 | 8 (4) | 5 (4) | BoxDevicePause service object |
| 73 | `receiptsAndTyping` | MAIN:614 | `bool Function() receiptsAndTyping = () => false;` | device-local switch for receipts and typing, read live | a | NO | NO | NO | NO | 0 (0) | 6 (1) | conversations_screen.dart:290 (default () => false) |
| 74 | `boxOwedRandom` | MAIN:619 | `Random boxOwedRandom = Random.secure();` | picks wait before arrival confirmations go out; replaced in tests | f | NO | NO | NO | NO | 0 (0) | 1 (1) | Random.secure(); assigned only in tests |
| 75 | `_boxOwedTimer` | MAIN:623 | `Timer? _boxOwedTimer;` | the one timer of the arrival-confirmation wait | d | 1168 via _cancelBoxOwedTimer | 1070 via _cancelBoxOwedTimer | NO | 1217 via _cancelBoxOwedTimer | 6 (1) | 0 (0) |  |
| 76 | `_boxOwedDue` | MAIN:629 | `final Map<String, DateTime?> _boxOwedDue = {};` | peer\|wire of every confirmation owed, with the moment it ends | c | 1168 via _cancelBoxOwedTimer | 1070 via _cancelBoxOwedTimer | NO | 1217 via _cancelBoxOwedTimer | 6 (2) | 3 (1) |  |
| 77 | `_boxOwedFlushing` | MAIN:632 | `final Set<int> _boxOwedFlushing = {};` | peers whose owed confirmations are being sent now | d | NO | NO | NO | NO | 2 (1) | 0 (0) |  |
| 78 | `_boxOwedRerun` | MAIN:636 | `final Set<int> _boxOwedRerun = {};` | peers asked for while their flush ran | d | 1168 via _cancelBoxOwedTimer | 1070 via _cancelBoxOwedTimer | NO | 1217 via _cancelBoxOwedTimer | 3 (1) | 0 (0) |  |
| 79 | `_boxReadReported` | MAIN:642 | `final Set<String> _boxReadReported = {};` | peer\|wire of every peer box message named in a rcpt r | d | 1169 | 1071 | NO | NO | 4 (2) | 1 (1) |  |
| 80 | `_boxSeenMarked` | MAIN:646 | `final Map<int, int> _boxSeenMarked = {};` | per chat, the seen mark this session last wrote | e | 1170 | 1072 | NO | NO | 3 (2) | 1 (1) |  |
| 81 | `_boxTypingSentAt` | MAIN:649 | `final Map<int, DateTime> _boxTypingSentAt = {};` | when this device last sent typing on into each chat | e | 1171 | 1073 | NO | NO | 3 (2) | 1 (1) |  |
| 82 | `_boxVoiceResends` | MAIN:653 | `final Map<int, Timer> _boxVoiceResends = {};` | per chat timer: typ v on again every 5 s while recording | d | 1137 via _cancelBoxVoiceTimers | 1053 via _cancelBoxVoiceTimers | 1098 via _cancelBoxVoiceTimers | 1216 via onDisconnect | 4 (1) | 1 (1) |  |
| 83 | `_boxVoiceTimers` | MAIN:656 | `final Map<int, Timer> _boxVoiceTimers = {};` | per chat timer: peer voice indicator expiry | d | 1137 via _cancelBoxVoiceTimers | 1053 via _cancelBoxVoiceTimers | 1098 via _cancelBoxVoiceTimers | 1216 via onDisconnect | 5 (2) | 1 (1) |  |
| 84 | `_pingEffectConsumerDisposed` | MAIN:660 | `bool _pingEffectConsumerDisposed = false;` | set in dispose; lets overlay microtask no-op | d | NO | NO | NO | 1211 | 1 (1) | 1 (1) |  |
| 85 | `_incomingSound` | MAIN:661 | `final IncomingMessageSoundService _incomingSound =` | no doc; incoming message sound service | a | NO | NO | NO | 1222 | 1 (1) | 4 (3) | self-built final; setIncomingMessageSoundEnabledForTest |
| 86 | `boxHiddenNotifier` | MAIN:667 | `BoxHiddenNotifier boxHiddenNotifier = BoxHiddenNotifier();` | native hidden-arrival card (H1); replaced in tests | f | NO | NO | NO | NO | 0 (0) | 2 (2) | BoxHiddenNotifier(); assigned only in tests |
| 87 | `boxCatchUp` | MAIN:672 | `BoxCatchUp boxCatchUp = BoxCatchUp();` | this device catch-up state (decision 102); replaced in tests | f | 1175 | NO | NO | 1221 | 10 (2) | 4 (1) | self-built BoxCatchUp(), a real stateful production service (reset MAIN:1175); f only because tests can replace it |
| 88 | `_typingStatus` | MAIN:676 | `final Map<int, bool> _typingStatus = {};` | no doc; partner typing per conversation | b | 1132 | 1048 | 1093 | NO | 6 (3) | 2 (2) | public isPartnerTyping |
| 89 | `_typingTimers` | MAIN:677 | `final Map<int, Timer> _typingTimers = {};` | no doc; typing expiry timers per conversation | d | 1136 | 1052 | 1097 | 1216 via onDisconnect | 9 (3) | 4 (1) |  |
| 90 | `_partnerRecordingVoice` | MAIN:678 | `final Map<int, bool> _partnerRecordingVoice =` | conversationId -> isRecording (inline comment) | b | 1138 | 1054 | 1099 | NO | 7 (3) | 1 (1) | public isPartnerRecordingVoice |
| 91 | `countdownTickNotifier` | MAIN:683 | `final ValueNotifier<int> countdownTickNotifier = ValueNotifier(0);` | ticks every second for countdown display | b | NO | NO | NO | 1223 | 1 (1) | 0 (0) | public field; widgets use it |
| 92 | `isRecordingVoice` | MAIN:687 | `bool isRecordingVoice = false;` | true while user holds mic; countdown skips ticks | b | NO | NO | NO | NO | 1 (1) | 0 (0) | public field; setIsRecordingVoice |
| 93 | `_composerFocusRequest` | MAIN:964 | `VoidCallback? _composerFocusRequest;` | registered by ChatInputBar to focus composer in gesture turn | a | NO | NO | NO | NO | 1 (1) | 2 (1) | setComposerFocusRequest <- chat_input_bar.dart:172, null at :196 |
| 94 | `_isDisposed` | MAIN:1206 | `bool _isDisposed = false;` | true once dispose ran; deferred callers check it | d | NO | NO | NO | 1210 | 1 (1) | 23 (7) | public getter isDisposed <- chat_detail_screen.dart:140 |

Doc gist is paraphrased from the `///` comment above the declaration (no doc = said so). The initial value is the text after `=` in the declaration column; `Timer?`/nullable fields start null.

## Writers and readers

Every use of every field in the 27 files, from `tools/fields_scan.py` (comments and string text masked; `$name` / `${...}` interpolations kept). Format: `file`: line (enclosing member; what makes it a write). The declaration line is omitted. A write inside a closure is attributed to the enclosing member. W/R counts in the heading.


### `_api` (MAIN:155) W=0 R=2

- W: none in the library (assigned from outside, see External users)
- R `send`: 500 (sendAntiQuantumNote), 827 (_encryptAndSend)

### `_mediaCrypto` (MAIN:156) W=1 R=1

- W `MAIN`: 160 (setMediaCryptoForTest; assign =)
- R `box_media_send`: 158 (_holdBoxMedia)

### `_emit` (MAIN:164) W=1 R=2

- W `MAIN`: 949 (setEmitCallback; assign =)
- R `decrypt`: 388 (_requestSessionRebuildForPeer), 407 (_askPeerToRekey)

### `_encryptionProvider` (MAIN:167) W=1 R=97

- W `MAIN`: 912 (setEncryptionProvider; assign =)
- R `MAIN`: 348 (_boxLists), 753 (_enrichReplyPreview), 783 (_buildReplyPreviewFromReplyingTo), 1163 (clearAll)
- R `actions`: 52 (deleteMessage)
- R `box`: 115 (_consumeBox), 137 (_readBox), 477 (confirmCalmHold), 619 (_clearCalmHold)
- R `box_actions`: 473 (_heldBoxTarget), 501 (_showBoxRow), 646 (_parkBoxAction), 675 (_applyParkedBoxActions), 724 (_applyBoxDelete), 784 (_clearBoxQuotes)
- R `box_alive`: 24 (get siblingToUnlink), 77 (get _vouchesRelay), 99 (_siblingAlivePass)
- R `box_friend_read`: 22 (_consumeFriendRequest), 35 (_readFriendRequest), 150 (_friendDeviceIsLive), 174 (_adoptCarriedList), 201 (friendRevokedDevices), 213 (ownDeviceList), 234 (_announceOwnListIfRevoked), 272 (_answerStaleView), 322 (_takeFriendHandoff), 382 (encryptForFriend), 411 (_sealOnSession), 509 (friendLiveDevices), 524 (cachedFriendLiveDevices), 534 (friendSessionUsable), 566 (_boxCoversPeer)
- R `box_local_rows`: 55 (_mergeLocalBoxRows), 104 (_localBoxRows), 161 (_keepBoxUnsent), 188 (_unsentBoxRows), 328 (applyStoredBoxLastMessages), 403 (_markBoxChatSeen)
- R `box_pump`: 98 (_kickAllPumps), 142 (_gateOpenFor), 155 (_pumpOnce), 197 (_nextWaiter), 263 (_sendWaiter), 299 (_sendWaiter), 375 (_dropWaiter), 399 (_friendQueueBusy), 419 (_holdForGate), 499 (_endWaiting), 517 (_endWaitingOfFriend)
- R `box_receipts`: 115 (_owedBoxDelivered), 134 (_flushOwedBoxDelivered), 265 (_reportBoxRead)
- R `box_relay`: 74 (_relayFriendFrame), 123 (_sendRelays), 284 (_readRelayed)
- R `box_resend`: 148 (_resendUnconfirmed), 206 (_resendOne)
- R `box_send`: 78 (_boxRoute), 190 (_prebuildBoxSessions), 308 (_sendOverBox), 521 (_sealBoxFrames)
- R `box_sibling_read`: 13 (_consumeSiblingBox), 18 (_readSiblingBox), 356 (_siblingDecryptFailed), 387 (encryptForOwnDevice), 419 (ownLiveDevices)
- R `box_store`: 72 (_boxReplyTo), 106 (_heldQuote), 182 (_startBoxCountdowns), 205 (_boxDecryptFailed), 247 (_consumeBoxMessage), 314 (_storeBoxMessage)
- R `box_sync`: 56 (_askSiblingToCatchUp), 178 (_answerCatchUp), 337 (_importCatchUp), 405 (_showCatchUp), 442 (_catchUpQuote)
- R `decrypt`: 73 (_originDeviceIsLive), 142 (_evaluateSenderListInfo), 275 (_persistDecryptedContent), 276 (_persistDecryptedContent), 321 (_persistDecryptedContent)
- R `events`: 20 (_clearChatLocally), 68 (_purgeConversationsLocally), 110 (_deleteMessageLocally)
- R `first_contact`: 57 (sendBoxFriendRequest)
- R `first_contact_accept`: 25 (_acceptBoxRequest)
- R `first_contact_friend`: 104 (lookupBoxPeerList), 135 (lookupFriendAddresses)
- R `first_contact_receive`: 19 (_readFirstContact), 168 (_takeFirstContactCopy)
- R `first_contact_relay`: 101 (_relayFriendship)
- R `profile`: 68 (syncOwnPhoto), 163 (_fanOutProfile)
- R `send`: 766 (_encryptAndSend), 950 (_encryptAndSend)

### `_conversationsProvider` (MAIN:168) W=1 R=77

- W `MAIN`: 940 (setConversationsProvider; assign =)
- R `MAIN`: 178 (get _effectiveActiveConversationId), 1198 (onLocalHistoryWiped)
- R `actions`: 27 (markConversationRead), 79 (editMessage), 111 (editMessage), 114 (editMessage), 145 (_revertPendingEdit), 148 (_revertPendingEdit), 163 (unpinMessage), 202 (removeExpiredMessages)
- R `box`: 569 (_announceHeld)
- R `box_actions`: 191 (_sendBoxAction), 490 (_heldBoxTarget), 696 (_takeBoxPin), 708 (_resolveBoxPin), 733 (_applyBoxDelete), 787 (_clearBoxQuotes), 979 (_pinOverBox), 1011 (_unpinOverBox)
- R `box_local_rows`: 108 (_localBoxRows), 330 (applyStoredBoxLastMessages), 340 (applyStoredBoxLastMessages), 385 (_markBoxChatSeen)
- R `box_media_send`: 72 (_sendMediaOverBox)
- R `box_pump`: 61 (_friendOfConversation), 187 (_sendOwedTimer), 429 (_holdForGate), 525 (_endWaitingOfFriend)
- R `box_receipts`: 203 (_sendBoxReadReceipt), 206 (_sendBoxReadReceipt)
- R `box_resend`: 151 (_resendUnconfirmed)
- R `box_send`: 85 (_boxRoute), 175 (_boxOnlyPeer)
- R `box_store`: 45 (_boxReplyTo), 158 (_startBoxCountdowns), 332 (_storeBoxMessage), 366 (_showBoxMessage), 379 (_showBoxMessage)
- R `box_sync`: 338 (_importCatchUp), 390 (_importCatchUp), 471 (_catchUpRow)
- R `events`: 16 (_clearChatLocally), 22 (_clearChatLocally), 35 (_clearChatLocally), 118 (_deleteMessageLocally), 125 (_deleteMessageLocally), 130 (_deleteMessageLocally), 153 (_maybeUpdateLastEdited), 155 (_maybeUpdateLastEdited)
- R `first_contact_accept`: 262 (_afterBoxFriendship)
- R `first_contact_friend`: 67 (_takeBoxTimer)
- R `history`: 151 (_addMessageToState), 154 (_addMessageToState)
- R `profile`: 329 (_afterProfileChange)
- R `send`: 26 (sendMessage), 29 (sendMessage), 41 (sendMessage), 82 (sendPing), 86 (sendPing), 122 (sendImageMessage), 126 (sendImageMessage), 206 (sendVoiceMessage), 215 (sendVoiceMessage), 233 (sendVoiceMessage), 290 (sendVideoMessage), 294 (sendVideoMessage), 360 (sendGif), 364 (sendGif), 429 (sendFileMessage), 433 (sendFileMessage), 511 (sendAntiQuantumNote), 547 (emitTyping), 549 (emitTyping), 566 (retryFailedMessage), 588 (_retryNow), 870 (_encryptAndSend), 1066 (_retrySendInPlace)

### `_tokenForReconnect` (MAIN:171) W=2 R=3

- W `MAIN`: 959 (setToken; assign =), 1177 (clearAll; assign =)
- R `send`: 482 (sendAntiQuantumNote), 822 (_encryptAndSend), 828 (_encryptAndSend)

### `_currentUserId` (MAIN:173) W=2 R=103

- W `MAIN`: 954 (setCurrentUserId; assign =), 1176 (clearAll; assign =)
- R `MAIN`: 341 (_boxLists), 350 (_boxLists), 414 (onDeviceListInvalidated), 433 (_newTempId), 697 (get currentUserId), 828 (_buildOptimisticMediaMessage), 919 (_forgetBoxMedia), 932 (boxMediaCiphertext), 1161 (clearAll)
- R `actions`: 44 (deleteMessage), 78 (editMessage), 91 (editMessage)
- R `box`: 27 (consumeBoxEntry), 573 (_announceHeld)
- R `box_actions`: 189 (_sendBoxAction), 308 (_retryBoxAction), 402 (_oweBoxFrames), 650 (_parkBoxAction), 819 (_reactOverBox), 915 (_deleteOverBox), 945 (_boxMediaRemoval)
- R `box_alive`: 25 (get siblingToUnlink), 78 (get _vouchesRelay), 98 (_siblingAlivePass)
- R `box_friend_read`: 214 (ownDeviceList), 235 (_announceOwnListIfRevoked), 273 (_answerStaleView)
- R `box_local_rows`: 34 (_mergeLocalBoxRows), 145 (_keepBoxUnsent), 186 (_unsentBoxRows), 189 (_unsentBoxRows), 289 (_boxRowFrom), 329 (applyStoredBoxLastMessages), 341 (applyStoredBoxLastMessages), 384 (_markBoxChatSeen)
- R `box_media_send`: 69 (_sendMediaOverBox), 230 (_uploadBoxMediaAndSend)
- R `box_pump`: 52 (sendWaitReason), 76 (kickSendPump), 97 (_kickAllPumps), 115 (_pumpLive), 412 (_holdForGate), 442 (_holdForGate), 453 (_retryJoinsLine), 516 (_endWaitingOfFriend), 551 (_endWaitingOfFriend)
- R `box_receipts`: 112 (_owedBoxDelivered), 133 (_flushOwedBoxDelivered), 142 (_flushOwedBoxDelivered), 169 (_flushOwedBoxDelivered), 174 (_flushOwedBoxDelivered), 200 (_sendBoxReadReceipt), 263 (_reportBoxRead), 454 (_takeBoxSignal)
- R `box_relay`: 75 (_relayFriendFrame)
- R `box_send`: 79 (_boxRoute), 192 (_prebuildBoxSessions), 333 (_sendOverBox), 406 (_sendOverBox), 482 (_sendOverBox), 522 (_sealBoxFrames), 636 (_noteBoxAnswers)
- R `box_sibling_read`: 388 (encryptForOwnDevice), 420 (ownLiveDevices)
- R `box_store`: 26 (_withBoxExtras), 161 (_startBoxCountdowns), 333 (_storeBoxMessage), 356 (_prefetchBoxMedia), 370 (_showBoxMessage), 378 (_showBoxMessage), 391 (_showBoxMessage)
- R `box_sync`: 19 (catchUpTick), 32 (catchUpTick), 36 (catchUpTick), 179 (_answerCatchUp), 203 (_answerCatchUp), 278 (_takeSyncResponse), 361 (_importCatchUp)
- R `decrypt`: 143 (_evaluateSenderListInfo), 292 (_persistDecryptedContent)
- R `first_contact`: 61 (sendBoxFriendRequest)
- R `first_contact_friend`: 33 (sendBoxChatTimer)
- R `first_contact_receive`: 169 (_takeFirstContactCopy)
- R `history`: 134 (_addMessageToState), 152 (_addMessageToState)
- R `profile`: 164 (_fanOutProfile)
- R `send`: 27 (sendMessage), 37 (sendMessage), 53 (sendMessage), 83 (sendPing), 92 (sendPing), 123 (sendImageMessage), 200 (sendVoiceMessage), 291 (sendVideoMessage), 361 (sendGif), 430 (sendFileMessage), 548 (emitTyping), 554 (emitTyping), 570 (retryFailedMessage), 593 (_retryNow), 765 (_encryptAndSend), 873 (_encryptAndSend), 1072 (_retrySendInPlace)

### `_activeConversationIdOverrideForTest` (MAIN:181) W=1 R=1

- W `MAIN`: 885 (setActiveConversationIdForTest; assign =)
- R `MAIN`: 177 (get _effectiveActiveConversationId)

### `_delayedRetryTimer` (MAIN:187) W=7 R=0

- W `send`: 1017 (_cancelDelayedRetry; .cancel()), 1018 (_cancelDelayedRetry; assign =), 1024 (_cancelDelayedRetryIfAny; .cancel()), 1025 (_cancelDelayedRetryIfAny; assign =), 1030 (_scheduleDelayedRetry; .cancel()), 1032 (_scheduleDelayedRetry; assign =), 1033 (_scheduleDelayedRetry; assign =)
- R: none in the library

### `_delayedRetryTempId` (MAIN:188) W=4 R=2

- W `send`: 1019 (_cancelDelayedRetry; assign =), 1026 (_cancelDelayedRetryIfAny; assign =), 1031 (_scheduleDelayedRetry; assign =), 1035 (_scheduleDelayedRetry; assign =)
- R `send`: 1016 (_cancelDelayedRetry), 1034 (_scheduleDelayedRetry)

### `_identityResetRebuildNotified` (MAIN:191) W=3 R=0

- W `MAIN`: 1074 (onConnect; .clear()), 1144 (clearAll; .clear())
- W `decrypt`: 402 (_askPeerToRekey; .add())
- R: none in the library

### `_rebuildRequestedPeers` (MAIN:197) W=4 R=0

- W `MAIN`: 1075 (onConnect; .clear()), 1145 (clearAll; .clear())
- W `box`: 247 (_readBox; .remove())
- W `decrypt`: 373 (_requestSessionRebuildForPeer; .add())
- R: none in the library

### `_emittedSendTempIds` (MAIN:203) W=5 R=2

- W `MAIN`: 1058 (onConnect; .clear()), 1103 (onConnect; .clear()), 1153 (clearAll; .clear())
- W `send`: 786 (_encryptAndSend; .add()), 998 (_markMessageFailed; .remove())
- R `box_pump`: 239 (_sendWaiter), 354 (_claimWaiter)

### `_identityRefusedSendTempIds` (MAIN:214) W=6 R=1

- W `MAIN`: 232 (markSendRefusedForIdentityForTest; .add()), 1059 (onConnect; .clear()), 1104 (onConnect; .clear()), 1154 (clearAll; .clear())
- W `send`: 796 (_encryptAndSend; .remove()), 963 (_encryptAndSend; .add())
- R `MAIN`: 219 (sendRefusedForIdentity)

### `_pumping` (MAIN:244) W=3 R=2

- W `MAIN`: 285 (_clearPumpState; .clear())
- W `box_pump`: 84 (kickSendPump; .add()), 130 (_runPump; .remove())
- R `box_pump`: 395 (_friendQueueBusy), 462 (_retryJoinsLine)

### `_pumpAgain` (MAIN:245) W=4 R=1

- W `MAIN`: 286 (_clearPumpState; .clear())
- W `box_pump`: 85 (kickSendPump; .add()), 121 (_runPump; .remove()), 131 (_runPump; .remove())
- R `box_pump`: 123 (_runPump)

### `_pumpOwned` (MAIN:248) W=5 R=5

- W `MAIN`: 287 (_clearPumpState; .clear())
- W `box_pump`: 310 (_sendWaiter; .remove()), 331 (_sendRamWaiter; .add()), 344 (_sendRamWaiter; .remove()), 357 (_claimWaiter; .add())
- R `box_media_send`: 80 (_sendMediaOverBox)
- R `box_pump`: 237 (_sendWaiter), 442 (_holdForGate), 467 (_retryJoinsLine)
- R `send`: 902 (_encryptAndSend)

### `_ramWaiting` (MAIN:253) W=9 R=5

- W `MAIN`: 288 (_clearPumpState; .clear()), 1062 (onConnect; .clear())
- W `actions`: 49 (deleteMessage; .remove())
- W `box_pump`: 337 (_sendRamWaiter; .remove()), 376 (_dropWaiter; .remove()), 418 (_holdForGate; .remove()), 434 (_holdForGate; []=), 497 (_endWaiting; .remove()), 531 (_endWaitingOfFriend; .remove())
- R `box_pump`: 106 (_kickAllPumps), 208 (_nextWaiter), 396 (_friendQueueBusy), 463 (_retryJoinsLine), 529 (_endWaitingOfFriend)

### `_sendNeverGoes` (MAIN:257) W=9 R=0

- W `MAIN`: 289 (_clearPumpState; .clear()), 1063 (onConnect; .clear())
- W `box_media_send`: 119 (_sendMediaOverBox; .add())
- W `box_pump`: 267 (_sendWaiter; .remove()), 306 (_sendWaiter; .remove()), 333 (_sendRamWaiter; .remove()), 340 (_sendRamWaiter; .remove())
- W `box_send`: 352 (_sendOverBox; .add())
- W `send`: 944 (_encryptAndSend; .add())
- R: none in the library

### `_timerOwed` (MAIN:261) W=3 R=1

- W `MAIN`: 291 (_clearPumpState; .clear())
- W `box_pump`: 186 (_sendOwedTimer; .remove())
- W `first_contact_friend`: 34 (sendBoxChatTimer; .add())
- R `box_pump`: 108 (_kickAllPumps)

### `_userDeletedTempIds` (MAIN:266) W=2 R=2

- W `MAIN`: 290 (_clearPumpState; .clear())
- W `actions`: 50 (deleteMessage; .add())
- R `box_pump`: 260 (_sendWaiter), 352 (_claimWaiter)

### `_boxResendDue` (MAIN:275) W=4 R=1

- W `MAIN`: 292 (_clearPumpState; .clear())
- W `box_pump`: 165 (_pumpOnce; .remove()), 519 (_endWaitingOfFriend; .remove())
- W `box_resend`: 128 (_markBoxResend; []??=)
- R `box_pump`: 111 (_kickAllPumps)

### `_boxSendSeq` (MAIN:281) W=1 R=1

- W `send`: 855 (_encryptAndSend; pre-inc/dec)
- R `box_pump`: 79 (kickSendPump)

### `_boxSentSeq` (MAIN:282) W=2 R=1

- W `MAIN`: 293 (_clearPumpState; .clear())
- W `box_send`: 407 (_sendOverBox; []=)
- R `box_resend`: 165 (_resendUnconfirmed)

### `_sendTokenByTempId` (MAIN:302) W=8 R=1

- W `MAIN`: 1064 (onConnect; .clear()), 1107 (onConnect; .removeWhere()), 1156 (clearAll; .clear())
- W `box_local_rows`: 53 (_mergeLocalBoxRows; .remove()), 212 (_unsentRow; []=)
- W `box_pump`: 268 (_sendWaiter; []=), 379 (_dropWaiter; .remove())
- W `send`: 729 (_sendTokenFor; .putIfAbsent())
- R `box_local_rows`: 47 (_mergeLocalBoxRows)

### `_boxTempIds` (MAIN:308) W=7 R=1

- W `MAIN`: 1065 (onConnect; .clear()), 1157 (clearAll; .clear())
- W `box_local_rows`: 52 (_mergeLocalBoxRows; .remove()), 213 (_unsentRow; .add())
- W `box_pump`: 269 (_sendWaiter; .add()), 378 (_dropWaiter; .remove())
- W `box_send`: 373 (_sendOverBox; .add())
- R `MAIN`: 1108 (onConnect)

### `_boxInFlight` (MAIN:312) W=6 R=5

- W `box_media_send`: 55 (_sendMediaOverBox; .add()), 147 (_sendMediaOverBox; .remove())
- W `box_pump`: 311 (_sendWaiter; .remove()), 358 (_claimWaiter; .add())
- W `box_send`: 305 (_sendOverBox; .add()), 495 (_sendOverBox; .remove())
- R `box_local_rows`: 46 (_mergeLocalBoxRows), 225 (_unsentRow), 229 (_unsentRow)
- R `box_pump`: 238 (_sendWaiter), 353 (_claimWaiter)

### `_boxUnsentTempIds` (MAIN:317) W=9 R=1

- W `MAIN`: 1066 (onConnect; .clear()), 1158 (clearAll; .clear())
- W `actions`: 48 (deleteMessage; .remove())
- W `box_local_rows`: 51 (_mergeLocalBoxRows; .remove()), 146 (_keepBoxUnsent; .add()), 214 (_unsentRow; .add())
- W `box_pump`: 270 (_sendWaiter; .add()), 377 (_dropWaiter; .remove())
- W `box_send`: 473 (_sendOverBox; .remove())
- R `box_pump`: 417 (_holdForGate)

### `_announcingOwnList` (MAIN:320) W=2 R=1

- W `box_friend_read`: 256 (_announceOwnListIfRevoked; assign =), 262 (_announceOwnListIfRevoked; assign =)
- R `box_friend_read`: 237 (_announceOwnListIfRevoked)

### `_staleViewsAnswered` (MAIN:324) W=4 R=0

- W `MAIN`: 1069 (onConnect; .clear()), 1167 (clearAll; .clear())
- W `box_friend_read`: 282 (_answerStaleView; .add()), 291 (_answerStaleView; .remove())
- R: none in the library

### `_boxLists` (MAIN:338) W=7 R=4

- W `MAIN`: 400 (refreshBoxDeviceLists; .refresh()), 412 (onDeviceListInvalidated; .invalidate()), 1068 (onConnect; .reset()), 1110 (onConnect; .reset()), 1166 (clearAll; .reset()), 1218 (dispose; .reset())
- W `box_friend_read`: 191 (_adoptCarriedList; .invalidate())
- R `box_alive`: 106 (_siblingAlivePass)
- R `box_send`: 96 (_boxRoute), 97 (_boxRoute)
- R `box_sync`: 60 (_askSiblingToCatchUp)

### `_decryptChainBySender` (MAIN:418) W=2 R=1

- W `MAIN`: 875 (_runDecryptSerialized; []=), 1143 (clearAll; .clear())
- R `MAIN`: 868 (_runDecryptSerialized)

### `_tempIdSeq` (MAIN:422) W=4 R=0

- W `MAIN`: 826 (_buildOptimisticMediaMessage; pre-inc/dec)
- W `box_local_rows`: 219 (_unsentRow; pre-inc/dec)
- W `send`: 51 (sendMessage; pre-inc/dec), 90 (sendPing; pre-inc/dec)
- R: none in the library

### `_tempIdMint` (MAIN:427) W=1 R=0

- W `MAIN`: 432 (_newTempId; pre-inc/dec)
- R: none in the library

### `_messages` (MAIN:437) W=39 R=56

- W `MAIN`: 762 (_reEnrichAllReplyQuotes; []=), 1046 (onConnect; assign =), 1129 (clearAll; assign =), 1183 (clearMessages; assign =), 1193 (onLocalHistoryWiped; assign =)
- W `actions`: 51 (deleteMessage; .remove()), 109 (editMessage; []=), 133 (_revertPendingEdit; []=), 201 (removeExpiredMessages; .removeWhere())
- W `box_actions`: 498 (_showBoxRow; []=), 770 (_clearBoxQuotes; []=)
- W `box_local_rows`: 81 (_mergeLocalBoxRows; assign =)
- W `box_media_send`: 240 (_uploadBoxMediaAndSend; []=)
- W `box_pump`: 381 (_dropWaiter; .removeWhere()), 488 (_setRow; []=)
- W `box_store`: 180 (_startBoxCountdowns; []=)
- W `events`: 27 (_clearChatLocally; .removeWhere()), 50 (onConversationsRemovedForUser; .removeWhere()), 115 (_deleteMessageLocally; .removeWhere())
- W `history`: 31 (loadCachedMessages; assign =), 105 (_installChat; assign =), 135 (_addMessageToState; .removeWhere()), 145 (_addMessageToState; []=), 147 (_addMessageToState; .add())
- W `send`: 65 (sendMessage; .add()), 103 (sendPing; .add()), 130 (sendImageMessage; .add()), 182 (_applyMediaPreview; []=), 232 (sendVoiceMessage; .add()), 298 (sendVideoMessage; .add()), 368 (sendGif; .add()), 436 (sendFileMessage; .add()), 603 (_retryNow; []=), 623 (_retryNow; []=), 644 (_retryNow; []=), 671 (_retryNow; []=), 706 (_retryNow; []=), 1001 (_markMessageFailed; []=), 1082 (_retrySendInPlace; []=)
- R `MAIN`: 692 (get messages), 730 (get loadedMessagesForTest), 744 (messageById), 754 (_enrichReplyPreview), 759 (_reEnrichAllReplyQuotes), 760 (_reEnrichAllReplyQuotes), 761 (_reEnrichAllReplyQuotes)
- R `actions`: 41 (deleteMessage), 82 (editMessage), 89 (editMessage), 131 (_revertPendingEdit), 189 (removeExpiredMessages)
- R `box_actions`: 465 (_heldBoxTarget), 497 (_showBoxRow), 651 (_parkBoxAction), 767 (_clearBoxQuotes), 768 (_clearBoxQuotes)
- R `box_local_rows`: 32 (_mergeLocalBoxRows), 33 (_mergeLocalBoxRows), 81 (_mergeLocalBoxRows), 391 (_markBoxChatSeen)
- R `box_media_send`: 59 (_sendMediaOverBox), 238 (_uploadBoxMediaAndSend), 240 (_uploadBoxMediaAndSend)
- R `box_pump`: 322 (_sendRamWaiter), 380 (_dropWaiter), 382 (_dropWaiter), 426 (_holdForGate), 464 (_retryJoinsLine), 486 (_setRow), 488 (_setRow), 535 (_endWaitingOfFriend)
- R `box_receipts`: 212 (_sendBoxReadReceipt)
- R `box_store`: 99 (_heldQuote), 168 (_startBoxCountdowns), 169 (_startBoxCountdowns)
- R `events`: 120 (_deleteMessageLocally), 137 (_deleteMessageLocally)
- R `history`: 42 (_updateCache), 71 (getMessages), 141 (_addMessageToState)
- R `send`: 180 (_applyMediaPreview), 182 (_applyMediaPreview), 563 (retryFailedMessage), 583 (_retryNow), 585 (_retryNow), 603 (_retryNow), 623 (_retryNow), 644 (_retryNow), 671 (_retryNow), 706 (_retryNow), 803 (_encryptAndSend), 999 (_markMessageFailed), 1001 (_markMessageFailed), 1045 (_retrySendInPlace), 1047 (_retrySendInPlace)

### `_openConversationId` (MAIN:441) W=2 R=10

- W `MAIN`: 1184 (clearMessages; assign =)
- W `history`: 97 (_installChat; assign =)
- R `box`: 585 (_announceHeld)
- R `box_local_rows`: 30 (_mergeLocalBoxRows), 388 (_markBoxChatSeen)
- R `box_receipts`: 204 (_sendBoxReadReceipt), 238 (_reportShownBoxChatRead)
- R `box_send`: 488 (_sendOverBox)
- R `box_store`: 159 (_startBoxCountdowns), 362 (_showBoxMessage)
- R `box_sync`: 425 (_showCatchUp)
- R `history`: 139 (_addMessageToState)

### `_conversationCache` (MAIN:447) W=12 R=19

- W `MAIN`: 702 (seedCacheForTest; []=), 1130 (clearAll; .clear()), 1194 (onLocalHistoryWiped; .clear())
- W `actions`: 195 (removeExpiredMessages; alias: list.removeWhere), 197 (removeExpiredMessages; .remove())
- W `box_actions`: 775 (_clearBoxQuotes; alias: cached[i] =)
- W `events`: 38 (_clearChatLocally; .remove()), 52 (onConversationsRemovedForUser; .remove()), 141 (_deleteMessageLocally; .remove())
- W `history`: 47 (_updateCache; .remove()), 49 (_updateCache; []=), 62 (_patchMessageInCache; alias: cache[idx] =)
- R `MAIN`: 734 (cacheMessageForTest)
- R `actions`: 53 (deleteMessage), 116 (editMessage), 135 (_revertPendingEdit), 191 (removeExpiredMessages), 192 (removeExpiredMessages)
- R `box_actions`: 467 (_heldBoxTarget), 652 (_parkBoxAction), 772 (_clearBoxQuotes)
- R `box_local_rows`: 82 (_mergeLocalBoxRows)
- R `box_pump`: 383 (_dropWaiter)
- R `box_send`: 490 (_sendOverBox)
- R `box_store`: 188 (_startBoxCountdowns), 383 (_showBoxMessage)
- R `events`: 136 (_deleteMessageLocally)
- R `history`: 16 (hasCachedMessages), 22 (cachedMessagesFor), 28 (loadCachedMessages), 58 (_patchMessageInCache)

### `_deletedMessageIds` (MAIN:451) W=3 R=9

- W `MAIN`: 1047 (onConnect; .clear()), 1131 (clearAll; .clear())
- W `events`: 97 (_deleteMessageLocally; .add())
- R `actions`: 142 (_revertPendingEdit)
- R `box_actions`: 463 (_heldBoxTarget), 478 (_heldBoxTarget), 513 (_replaceBoxRow), 800 (_clearBoxQuotes)
- R `box_local_rows`: 61 (_mergeLocalBoxRows), 352 (applyStoredBoxLastMessages)
- R `box_resend`: 172 (_resendUnconfirmed)
- R `history`: 108 (_installChat)

### `_replyingToMessage` (MAIN:454) W=11 R=7

- W `MAIN`: 804 (_clearReplyingToAfterSendStart; assign =), 973 (setReplyingTo; assign =), 982 (clearReplyingTo; assign =), 991 (beginEditMessage; assign =), 1055 (onConnect; assign =), 1100 (onConnect; assign =), 1139 (clearAll; assign =), 1195 (onLocalHistoryWiped; assign =)
- W `events`: 30 (_clearChatLocally; assign =)
- W `history`: 99 (_installChat; assign =)
- W `send`: 67 (sendMessage; assign =)
- R `MAIN`: 694 (get replyingToMessage), 771 (_replyTargetIn), 803 (_clearReplyingToAfterSendStart), 981 (clearReplyingTo)
- R `events`: 29 (_clearChatLocally)
- R `history`: 98 (_installChat)
- R `send`: 66 (sendMessage)

### `_editingMessage` (MAIN:458) W=8 R=4

- W `MAIN`: 990 (beginEditMessage; assign =), 999 (cancelEditMessage; assign =), 1056 (onConnect; assign =), 1101 (onConnect; assign =), 1140 (clearAll; assign =), 1196 (onLocalHistoryWiped; assign =)
- W `events`: 33 (_clearChatLocally; assign =)
- W `history`: 102 (_installChat; assign =)
- R `MAIN`: 695 (get editingMessage), 998 (cancelEditMessage)
- R `events`: 32 (_clearChatLocally)
- R `history`: 101 (_installChat)

### `_pendingEdits` (MAIN:463) W=8 R=1

- W `MAIN`: 1057 (onConnect; .clear()), 1102 (onConnect; .clear()), 1141 (clearAll; .clear()), 1197 (onLocalHistoryWiped; .clear())
- W `actions`: 104 (editMessage; []=), 129 (_revertPendingEdit; .remove())
- W `box_actions`: 888 (_editOverBox; []=), 894 (_editOverBox; .remove())
- R `box_actions`: 877 (_editOverBox)

### `_showPingEffect` (MAIN:465) W=4 R=1

- W `MAIN`: 1011 (clearPingEffect; assign =), 1142 (clearAll; assign =)
- W `box_store`: 372 (_showBoxMessage; assign =)
- W `send`: 104 (sendPing; assign =)
- R `MAIN`: 696 (get showPingEffect)

### `_pingEffectFiredIds` (MAIN:472) W=3 R=0

- W `MAIN`: 1078 (onConnect; .clear()), 1146 (clearAll; .clear())
- W `box_store`: 371 (_showBoxMessage; .add())
- R: none in the library

### `_boxUnsaved` (MAIN:477) W=8 R=7

- W `MAIN`: 1081 (onConnect; .clear()), 1147 (clearAll; .clear())
- W `box_actions`: 500 (_showBoxRow; []=), 727 (_applyBoxDelete; .remove()), 780 (_clearBoxQuotes; []=)
- W `box_store`: 184 (_startBoxCountdowns; []=), 323 (_storeBoxMessage; []=), 338 (_storeBoxMessage; .remove())
- R `box`: 127 (_readBox)
- R `box_actions`: 466 (_heldBoxTarget), 500 (_showBoxRow), 778 (_clearBoxQuotes)
- R `box_relay`: 276 (_readRelayed)
- R `box_sibling_read`: 23 (_readSiblingBox)
- R `box_store`: 184 (_startBoxCountdowns)

### `_boxSessionEpoch` (MAIN:482) W=2 R=2

- W `MAIN`: 1082 (onConnect; assign ++), 1148 (clearAll; assign ++)
- R `MAIN`: 871 (_runDecryptSerialized)
- R `box_store`: 295 (get _boxReadStale)

### `_boxHeld` (MAIN:489) W=8 R=4

- W `MAIN`: 1083 (onConnect; .clear()), 1149 (clearAll; .clear())
- W `box`: 204 (_readBox; .remove()), 246 (_readBox; .remove()), 442 (_holdForeign; []=), 551 (_holdForeignFrame; []=), 598 (_holdBehindForeignFrame; []=), 605 (_dropHeld; .remove())
- R `box`: 203 (_readBox), 441 (_holdForeign), 550 (_holdForeignFrame), 597 (_holdBehindForeignFrame)

### `_calmHolds` (MAIN:493) W=14 R=10

- W `MAIN`: 709 (seedCalmHoldForTest; []=), 723 (clearCalmHoldForTest; .remove()), 1084 (onConnect; .clear()), 1150 (clearAll; .clear())
- W `box`: 209 (_readBox; .remove()), 431 (_holdForeign; []=), 439 (_holdForeignFrame; alias: held.firstReceivedAt =), 464 (_holdForeign; .remove()), 480 (confirmCalmHold; alias: hold.state =), 488 (confirmCalmHold; .remove()), 506 (confirmCalmHold; .remove()), 513 (confirmCalmHold; .remove()), 517 (confirmCalmHold; alias: hold.state =), 617 (_clearCalmHold; .remove())
- R `MAIN`: 236 (hasCalmHold)
- R `box`: 207 (_readBox), 425 (_holdForeign), 469 (calmHoldState), 476 (confirmCalmHold), 485 (confirmCalmHold), 487 (confirmCalmHold), 500 (confirmCalmHold), 512 (confirmCalmHold)
- R `box_friend_read`: 460 (_friendPermit)

### `boxOutbox` (MAIN:497) W=0 R=30

- W: none in the library (assigned from outside, see External users)
- R `MAIN`: 340 (_boxLists), 387 (_markBoxListsReady)
- R `box_actions`: 190 (_sendBoxAction), 336 (_resendBoxAction), 946 (_boxMediaRemoval)
- R `box_alive`: 97 (_siblingAlivePass)
- R `box_friend_read`: 464 (_friendPermit), 554 (boxFriendPending), 564 (_boxCoversPeer)
- R `box_media_send`: 64 (_sendMediaOverBox)
- R `box_pump`: 141 (_gateOpenFor), 156 (_pumpOnce), 459 (_retryJoinsLine)
- R `box_receipts`: 370 (_sendBoxSignal)
- R `box_relay`: 76 (_relayFriendFrame), 124 (_sendRelays)
- R `box_resend`: 149 (_resendUnconfirmed)
- R `box_send`: 191 (_prebuildBoxSessions)
- R `box_sync`: 55 (_askSiblingToCatchUp), 123 (_sendCatchUpFrame), 177 (_answerCatchUp), 277 (_takeSyncResponse)
- R `first_contact`: 60 (sendBoxFriendRequest)
- R `first_contact_end`: 26 (endBoxFriendship), 136 (sealAccountGoodbyes)
- R `first_contact_friend`: 20 (sendBoxChatTimer)
- R `first_contact_relay`: 17 (_relayToSiblings), 59 (_siblingTargets)
- R `profile`: 162 (_fanOutProfile)
- R `send`: 850 (_encryptAndSend)

### `boxSiblings` (MAIN:502) W=0 R=1

- W: none in the library (assigned from outside, see External users)
- R `box_sibling_read`: 19 (_readSiblingBox)

### `boxAlive` (MAIN:508) W=0 R=7

- W: none in the library (assigned from outside, see External users)
- R `box_alive`: 17 (siblingLastHeardAt), 23 (get siblingToUnlink), 42 (keepSibling), 51 (_heardFromSibling), 64 (_siblingReadsRelays), 76 (get _vouchesRelay), 96 (_siblingAlivePass)

### `boxFriends` (MAIN:514) W=0 R=20

- W: none in the library (assigned from outside, see External users)
- R `MAIN`: 386 (_markBoxListsReady)
- R `box`: 249 (_readBox), 264 (_readBox)
- R `box_friend_read`: 36 (_readFriendRequest), 236 (_announceOwnListIfRevoked), 274 (_answerStaleView), 437 (_sealOnSession), 553 (boxFriendPending)
- R `box_pump`: 233 (_sendWaiter)
- R `box_relay`: 19 (_noteFriendRelays)
- R `box_send`: 174 (_boxOnlyPeer)
- R `box_store`: 218 (_boxDecryptFailed)
- R `box_sync`: 20 (catchUpTick)
- R `first_contact`: 59 (sendBoxFriendRequest)
- R `first_contact_accept`: 27 (_acceptBoxRequest), 274 (_befriendOnHandoff)
- R `first_contact_end`: 25 (endBoxFriendship)
- R `first_contact_friend`: 22 (sendBoxChatTimer), 62 (_takeBoxTimer)
- R `profile`: 294 (_takeFriendProfile)

### `boxFirstContact` (MAIN:519) W=0 R=11

- W: none in the library (assigned from outside, see External users)
- R `first_contact`: 58 (sendBoxFriendRequest)
- R `first_contact_accept`: 26 (_acceptBoxRequest), 233 (declineBoxFriendRequest), 273 (_befriendOnHandoff)
- R `first_contact_end`: 24 (endBoxFriendship), 65 (_takeGoodbye), 229 (sealAccountGoodbyes)
- R `first_contact_friend`: 89 (lookupBoxPeerList)
- R `first_contact_receive`: 18 (_readFirstContact), 167 (_takeFirstContactCopy)
- R `first_contact_relay`: 91 (_relayFriendship)

### `_crossingsInFlight` (MAIN:523) W=2 R=2

- W `first_contact_receive`: 85 (_takeCrossedRequest; []=), 90 (_takeCrossedRequest; .remove())
- R `first_contact`: 219 (_retireUnansweredRequest)
- R `first_contact_receive`: 89 (_takeCrossedRequest)

### `lookupHandle` (MAIN:528) W=0 R=2

- W: none in the library (assigned from outside, see External users)
- R `first_contact_accept`: 42 (_acceptBoxRequest)
- R `first_contact_friend`: 90 (lookupBoxPeerList)

### `onBoxContactsChanged` (MAIN:532) W=0 R=11

- W: none in the library (assigned from outside, see External users)
- R `first_contact`: 158 (sendBoxFriendRequest), 199 (sendBoxFriendRequest), 207 (sendBoxFriendRequest)
- R `first_contact_accept`: 67 (_acceptBoxRequest), 237 (declineBoxFriendRequest), 260 (_afterBoxFriendship)
- R `first_contact_end`: 87 (_afterBoxFriendshipEnded)
- R `first_contact_receive`: 66 (_readFirstContact), 174 (_takeFirstContactCopy), 215 (_takeFirstContactCopy)
- R `profile`: 328 (_afterProfileChange)

### `onBoxFriendshipMade` (MAIN:535) W=0 R=1

- W: none in the library (assigned from outside, see External users)
- R `first_contact_accept`: 261 (_afterBoxFriendship)

### `onBoxFriendshipEnded` (MAIN:539) W=0 R=1

- W: none in the library (assigned from outside, see External users)
- R `first_contact_end`: 77 (_takeGoodbye)

### `boxMedia` (MAIN:545) W=0 R=7

- W: none in the library (assigned from outside, see External users)
- R `MAIN`: 918 (_forgetBoxMedia), 931 (boxMediaCiphertext)
- R `box_actions`: 950 (_boxMediaRemoval)
- R `box_local_rows`: 66 (_mergeLocalBoxRows)
- R `box_media_send`: 232 (_uploadBoxMediaAndSend), 236 (_uploadBoxMediaAndSend)
- R `box_store`: 358 (_prefetchBoxMedia)

### `profilePhotos` (MAIN:551) W=0 R=10

- W: none in the library (assigned from outside, see External users)
- R `first_contact_accept`: 213 (_befriendServed), 286 (_befriendOnHandoff)
- R `first_contact_receive`: 146 (_finishCrossedRequest)
- R `profile`: 39 (setOwnProfilePhoto), 50 (removeOwnProfilePhoto), 67 (syncOwnPhoto), 104 (_refreshOwnPhotoIfStale), 146 (_announceOwnPhotoOnce), 292 (_takeFriendProfile), 316 (_takeOwnProfile)

### `profilePhotoScaler` (MAIN:557) W=0 R=1

- W: none in the library (assigned from outside, see External users)
- R `profile`: 41 (setOwnProfilePhoto)

### `_announcingProfile` (MAIN:562) W=2 R=1

- W `profile`: 125 (_announceOwnPhoto; assign =), 136 (_announceOwnPhoto; assign =)
- R `profile`: 121 (_announceOwnPhoto)

### `_profileAnnounceAgain` (MAIN:563) W=2 R=1

- W `profile`: 122 (_announceOwnPhoto; assign =), 128 (_announceOwnPhoto; assign =)
- R `profile`: 130 (_announceOwnPhoto)

### `_syncingProfile` (MAIN:566) W=2 R=1

- W `profile`: 74 (syncOwnPhoto; assign =), 83 (syncOwnPhoto; assign =)
- R `profile`: 70 (syncOwnPhoto)

### `_profileSyncAgain` (MAIN:567) W=2 R=1

- W `profile`: 71 (syncOwnPhoto; assign =), 77 (syncOwnPhoto; assign =)
- R `profile`: 79 (syncOwnPhoto)

### `_profileFilesChecked` (MAIN:570) W=3 R=1

- W `MAIN`: 1086 (onConnect; assign =), 1152 (clearAll; assign =)
- W `profile`: 94 (_syncOwnPhotoOnce; assign =)
- R `profile`: 93 (_syncOwnPhotoOnce)

### `_profileSent` (MAIN:575) W=3 R=1

- W `MAIN`: 1085 (onConnect; .clear()), 1151 (clearAll; .clear())
- W `profile`: 273 (_sendProfileFrame; .add())
- R `profile`: 239 (_sendProfileFrame)

### `_boxMediaBodies` (MAIN:583) W=4 R=3

- W `MAIN`: 1067 (onConnect; .clear()), 1165 (clearAll; .clear())
- W `box_media_send`: 159 (_holdBoxMedia; []=), 228 (_uploadBoxMediaAndSend; .remove())
- R `box_media_send`: 108 (_sendMediaOverBox)
- R `box_pump`: 328 (_sendRamWaiter)
- R `send`: 602 (_retryNow)

### `_boxActionFailures` (MAIN:587) W=2 R=2

- W `MAIN`: 1224 (dispose; .close())
- W `box_actions`: 450 (_boxActionFailed; .add())
- R `MAIN`: 606 (get boxActionFailures)
- R `box_actions`: 450 (_boxActionFailed)

### `_boxActionRetries` (MAIN:593) W=4 R=4

- W `box_actions`: 325 (_retryBoxAction; .remove()), 417 (_oweBoxFrames; []=), 438 (_dropBoxActionRetry; .remove()), 445 (_dropBoxActionRetries; .clear())
- R `box_actions`: 304 (_retryBoxAction), 323 (_retryBoxAction), 432 (_retryBoxActionsNow), 442 (_dropBoxActionRetries)

### `_boxActionSends` (MAIN:597) W=2 R=1

- W `box_actions`: 274 (_sendBoxAction; []=), 446 (_dropBoxActionRetries; .clear())
- R `box_actions`: 273 (_sendBoxAction)

### `_boxActionSendSeq` (MAIN:598) W=2 R=0

- W `box_actions`: 188 (_sendBoxAction; pre-inc/dec)
- W `box_send`: 416 (_sendOverBox; pre-inc/dec)
- R: none in the library

### `_boxPaused` (MAIN:602) W=8 R=5

- W `MAIN`: 1174 (clearAll; .clear()), 1220 (dispose; .clear())
- W `box`: 32 (consumeBoxEntry; .resume())
- W `box_relay`: 140 (_sendRelays; .admit())
- W `box_send`: 143 (_boxRoute; .admit()), 156 (_boxRoute; .admit()), 649 (_noteBoxAnswer; .resume()), 657 (_noteBoxAnswer; .full())
- R `box_alive`: 124 (_siblingAlivePass)
- R `box_send`: 142 (_boxRoute), 155 (_boxRoute)
- R `box_sync`: 85 (_askSiblingToCatchUp)
- R `profile`: 249 (_sendProfileFrame)

### `receiptsAndTyping` (MAIN:614) W=0 R=6

- W: none in the library (assigned from outside, see External users)
- R `box_receipts`: 202 (_sendBoxReadReceipt), 305 (_sendBoxTyping), 328 (_sendBoxRecordingVoice), 339 (_sendBoxRecordingVoice), 441 (_takeBoxSignal), 459 (_takeBoxSignal)

### `boxOwedRandom` (MAIN:619) W=0 R=1

- W: none in the library (assigned from outside, see External users)
- R `box_receipts`: 60 (onBoxReadsIdle)

### `_boxOwedTimer` (MAIN:623) W=6 R=0

- W `box_receipts`: 71 (_armBoxOwedTimer; .cancel()), 72 (_armBoxOwedTimer; assign =), 80 (_armBoxOwedTimer; assign =), 89 (_boxOwedTimerFired; assign =), 99 (_cancelBoxOwedTimer; .cancel()), 100 (_cancelBoxOwedTimer; assign =)
- R: none in the library

### `_boxOwedDue` (MAIN:629) W=6 R=3

- W `box_pump`: 520 (_endWaitingOfFriend; .removeWhere())
- W `box_receipts`: 63 (onBoxReadsIdle; []=), 91 (_boxOwedTimerFired; .removeWhere()), 101 (_cancelBoxOwedTimer; .clear()), 114 (_owedBoxDelivered; .putIfAbsent()), 137 (_flushOwedBoxDelivered; .removeWhere())
- R `box_receipts`: 53 (onBoxReadsIdle), 75 (_armBoxOwedTimer), 158 (_flushOwedBoxDelivered)

### `_boxOwedFlushing` (MAIN:632) W=2 R=0

- W `box_receipts`: 144 (_flushOwedBoxDelivered; .add()), 173 (_flushOwedBoxDelivered; .remove())
- R: none in the library

### `_boxOwedRerun` (MAIN:636) W=3 R=0

- W `box_receipts`: 102 (_cancelBoxOwedTimer; .clear()), 145 (_flushOwedBoxDelivered; .add()), 174 (_flushOwedBoxDelivered; .remove())
- R: none in the library

### `_boxReadReported` (MAIN:642) W=4 R=1

- W `MAIN`: 1071 (onConnect; .clear()), 1169 (clearAll; .clear())
- W `box_receipts`: 223 (_sendBoxReadReceipt; .add()), 258 (_reportBoxRead; .remove())
- R `box_receipts`: 156 (_flushOwedBoxDelivered)

### `_boxSeenMarked` (MAIN:646) W=3 R=1

- W `MAIN`: 1072 (onConnect; .clear()), 1170 (clearAll; .clear())
- W `box_local_rows`: 402 (_markBoxChatSeen; []=)
- R `box_local_rows`: 401 (_markBoxChatSeen)

### `_boxTypingSentAt` (MAIN:649) W=3 R=1

- W `MAIN`: 1073 (onConnect; .clear()), 1171 (clearAll; .clear())
- W `box_receipts`: 309 (_sendBoxTyping; []=)
- R `box_receipts`: 307 (_sendBoxTyping)

### `_boxVoiceResends` (MAIN:653) W=4 R=1

- W `box_receipts`: 327 (_sendBoxRecordingVoice; .remove()), 338 (_sendBoxRecordingVoice; []=), 341 (_sendBoxRecordingVoice; .remove()), 354 (_cancelBoxVoiceTimers; .clear())
- R `box_receipts`: 351 (_cancelBoxVoiceTimers)

### `_boxVoiceTimers` (MAIN:656) W=5 R=1

- W `box_receipts`: 355 (_cancelBoxVoiceTimers; .clear()), 510 (_showBoxTyping; .remove()), 513 (_showBoxTyping; []=), 514 (_showBoxTyping; .remove())
- W `history`: 170 (_addMessageToState; .remove())
- R `box_receipts`: 351 (_cancelBoxVoiceTimers)

### `_pingEffectConsumerDisposed` (MAIN:660) W=1 R=1

- W `MAIN`: 1211 (dispose; assign =)
- R `MAIN`: 1010 (clearPingEffect)

### `_incomingSound` (MAIN:661) W=1 R=4

- W `MAIN`: 1222 (dispose; .dispose())
- R `MAIN`: 890 (setIncomingMessageSoundEnabledForTest), 894 (get incomingSoundRequestsForTest)
- R `box`: 586 (_announceHeld)
- R `box_store`: 392 (_showBoxMessage)

### `boxHiddenNotifier` (MAIN:667) W=0 R=2

- W: none in the library (assigned from outside, see External users)
- R `box`: 576 (_announceHeld)
- R `box_store`: 334 (_storeBoxMessage)

### `boxCatchUp` (MAIN:672) W=10 R=4

- W `MAIN`: 1175 (clearAll; .reset()), 1221 (dispose; .reset())
- W `box_sync`: 157 (_takeSyncRequest; .mayAnswer()), 183 (_answerCatchUp; .forgetAnswer()), 191 (_answerCatchUp; .forgetAnswer()), 222 (_answerCatchUp; .forgetAnswer()), 229 (_answerCatchUp; .forgetAnswer()), 244 (_answerCatchUp; .forgetAnswer()), 255 (_answerCatchUp; .forgetAnswer()), 317 (_takeSyncResponse; .markImported())
- R `box_sync`: 21 (catchUpTick), 207 (_answerCatchUp), 280 (_takeSyncResponse), 301 (_takeSyncResponse)

### `_typingStatus` (MAIN:676) W=6 R=2

- W `MAIN`: 1048 (onConnect; .clear()), 1093 (onConnect; .clear()), 1132 (clearAll; .clear())
- W `box_receipts`: 501 (_showBoxTyping; []=), 504 (_showBoxTyping; []=)
- W `history`: 167 (_addMessageToState; []=)
- R `MAIN`: 897 (isPartnerTyping)
- R `history`: 164 (_addMessageToState)

### `_typingTimers` (MAIN:677) W=9 R=4

- W `MAIN`: 1052 (onConnect; .clear()), 1097 (onConnect; .clear()), 1123 (onDisconnect; .clear()), 1136 (clearAll; .clear())
- W `box_receipts`: 500 (_showBoxTyping; .remove()), 503 (_showBoxTyping; []=), 505 (_showBoxTyping; .remove())
- W `history`: 165 (_addMessageToState; nested .cancel()), 166 (_addMessageToState; .remove())
- R `MAIN`: 1049 (onConnect), 1094 (onConnect), 1120 (onDisconnect), 1133 (clearAll)

### `_partnerRecordingVoice` (MAIN:678) W=7 R=1

- W `MAIN`: 1054 (onConnect; .clear()), 1099 (onConnect; .clear()), 1138 (clearAll; .clear())
- W `box_receipts`: 512 (_showBoxTyping; []=), 515 (_showBoxTyping; .remove()), 519 (_showBoxTyping; .remove())
- W `history`: 169 (_addMessageToState; .remove())
- R `MAIN`: 900 (isPartnerRecordingVoice)

### `countdownTickNotifier` (MAIN:683) W=1 R=0

- W `MAIN`: 1223 (dispose; .dispose())
- R: none in the library

### `isRecordingVoice` (MAIN:687) W=1 R=0

- W `MAIN`: 904 (setIsRecordingVoice; assign =)
- R: none in the library

### `_composerFocusRequest` (MAIN:964) W=1 R=2

- W `MAIN`: 969 (setComposerFocusRequest; assign =)
- R `MAIN`: 975 (setReplyingTo), 992 (beginEditMessage)

### `_isDisposed` (MAIN:1206) W=1 R=23

- W `MAIN`: 1210 (dispose; assign =)
- R `MAIN`: 1205 (get isDisposed)
- R `box_alive`: 45 (keepSibling), 56 (_heardFromSibling), 111 (_siblingAlivePass), 121 (_siblingAlivePass), 151 (_siblingAlivePass)
- R `box_local_rows`: 29 (_mergeLocalBoxRows), 339 (applyStoredBoxLastMessages)
- R `box_pump`: 77 (kickSendPump), 99 (_kickAllPumps), 115 (_pumpLive)
- R `box_receipts`: 73 (_armBoxOwedTimer), 135 (_flushOwedBoxDelivered), 142 (_flushOwedBoxDelivered), 169 (_flushOwedBoxDelivered), 174 (_flushOwedBoxDelivered)
- R `box_sync`: 20 (catchUpTick), 65 (_askSiblingToCatchUp), 390 (_importCatchUp)
- R `profile`: 69 (syncOwnPhoto), 79 (syncOwnPhoto), 130 (_announceOwnPhoto), 200 (_fanOutProfile)

### Aliased writes (mutation through a local that aliases a field element)

The scan only sees mutation spelled on the field name; these are written by hand after reading the code:
- `_conversationCache` lists mutated through aliases: history:62 `cache[idx] = patch(...)` (`_patchMessageInCache`), actions:195 `list.removeWhere` (`removeExpiredMessages`), box_actions:775 `cached[i] = cleared(...)` (`_clearBoxQuotes`). `_heldBoxTarget` box_actions:467 reads only.
- `_calmHolds` values (class `CalmHold`) mutated in place: box:439 `held.firstReceivedAt =`, box:480 and box:517 `hold.state =`.
- `_boxActionRetries` values (class `_BoxActionRetry`) mutated in place: box_actions:306,307,314,320,328,352,353,381,426,427,443 (see Helper classes).
- `_messages` is exposed LIVE by getter `messages` (MAIN:692, no copy); 9 non-test lib users read it (External users). Rows are replaced (`_messages[i] = ...`, e.g. box_actions:771) not mutated; `MessageModel` mutability not checked (see Not verified).
- Fields passed as arguments: `_messages` -> `enrichMessageReplyPreview(messagesForLookup: _messages)` MAIN:754 and `_installChat(conversationId, _messages)` history:71 (`_installChat` builds a new list, history:105); `_boxSentSeq` -> `sentSeq:` box_resend:165 (read); `_messages`, `_boxUnsaved.values`, `_conversationCache[...]` iterated in `_heldBoxTarget` box_actions:464-468 (read).

## External users (outside the 27 files)

From `lsp references` run one at a time (outputs in `tools/lsp/`, `tools/lsp2/`). "lib" = non-test code under `frontend/lib/`; "test" = reference count in `frontend/test`. Counts exclude references inside the 27 library files. The scan and LSP agree on in-library counts for `boxOutbox` (31) and `boxFriends` (21).

### Public fields, getters and injectors

| symbol | declared | LSP total | in library | external lib users | tests |
|---|---|---|---|---|---|
| `boxActionFailures` | see decl | 3 | 1 | screens/chat_detail_screen.dart:208 | 1 |
| `boxAlive` | see decl | 11 | 8 | providers/connection_provider.dart:614 | 2 |
| `boxCatchUp` | see decl | 24 | 15 | none | 9 |
| `boxFirstContact` | see decl | 20 | 12 | providers/connection/connection_provider.box.dart:213, providers/connection_provider.dart:605 | 6 |
| `boxFriends` | see decl | 36 | 21 | providers/connection/connection_provider.box.dart:212, providers/connection_provider.dart:604, screens/privacy_safety_screen.dart:245 | 12 |
| `boxHiddenNotifier` | see decl | 7 | 3 | none | 4 |
| `boxMedia` | see decl | 13 | 8 | providers/connection/connection_provider.box.dart:214, providers/connection_provider.dart:606 | 3 |
| `boxOutbox` | see decl | 49 | 31 | providers/connection/connection_provider.box.dart:210, providers/connection_provider.dart:602 | 16 |
| `boxOwedRandom` | see decl | 19 | 2 | none | 17 |
| `boxSiblings` | see decl | 15 | 2 | providers/connection/connection_provider.box.dart:211, providers/connection_provider.dart:603 | 11 |
| `cacheMessageForTest` | see decl | 2 | 1 | none | 1 |
| `clearCalmHoldForTest` | see decl | 4 | 1 | none | 3 |
| `countdownTickNotifier` | see decl | 7 | 2 | screens/conversations_screen.dart:251, widgets/conversation_tile.dart:178, widgets/message/message_metadata_row.dart:136, widgets/message/voice_message_content.dart:404 | 1 |
| `currentUserId` | see decl | 2 | 1 | widgets/audio/playback_controller.dart:172 | 0 |
| `editingMessage` | see decl | 21 | 1 | widgets/input/chat_input_bar.dart:174, widgets/input/chat_input_bar.dart:271, widgets/input/chat_input_bar/send.dart:316, widgets/input/chat_input_bar/send.dart:374, widgets/input/chat_input_bar/send.dart:421, widgets/input/chat_input_bar/send.dart:431 | 14 |
| `hasCalmHold` | see decl | 7 | 2 | providers/connection_provider.dart:571 | 4 |
| `incomingSoundRequestsForTest` | see decl | 13 | 1 | none | 12 |
| `isDisposed` | see decl | 3 | 1 | screens/chat_detail_screen.dart:140 | 1 |
| `isRecordingVoice` | see decl | 6 | 2 | screens/chat_detail/header.dart:111, screens/conversations_screen.dart:248 | 2 |
| `loadedMessagesForTest` | see decl | 6 | 1 | none | 5 |
| `lookupHandle` | see decl | 5 | 3 | providers/connection_provider.dart:699 | 1 |
| `markSendRefusedForIdentityForTest` | see decl | 4 | 1 | none | 3 |
| `messages` | see decl | 207 | 2 | screens/chat_detail/scroll.dart:208, screens/chat_detail_screen.dart:154, widgets/input/chat_input_bar.dart:367, widgets/message/chat_message_bubble.dart:70, widgets/message/chat_message_bubble.dart:96, widgets/message/media_gallery.dart:116, widgets/message/video_fullscreen_view.dart:138, widgets/message/voice_message_content.dart:93, widgets/message/voice_message_content.dart:132 | 196 |
| `onBoxContactsChanged` | see decl | 13 | 12 | providers/connection_provider.dart:700 | 0 |
| `onBoxFriendshipEnded` | see decl | 5 | 2 | providers/connection_provider.dart:702 | 2 |
| `onBoxFriendshipMade` | see decl | 3 | 2 | providers/connection_provider.dart:701 | 0 |
| `profilePhotoScaler` | see decl | 3 | 2 | none | 1 |
| `profilePhotos` | see decl | 14 | 11 | providers/connection/connection_provider.box.dart:215, providers/connection_provider.dart:608 | 1 |
| `receiptsAndTyping` | see decl | 17 | 7 | screens/conversations_screen.dart:290 | 9 |
| `replyingToMessage` | see decl | 17 | 1 | widgets/input/chat_input_bar.dart:173, widgets/input/chat_input_bar.dart:268, widgets/input/chat_input_bar/send.dart:315 | 13 |
| `seedCacheForTest` | see decl | 16 | 1 | none | 15 |
| `seedCalmHoldForTest` | see decl | 11 | 1 | none | 10 |
| `sendRefusedForIdentity` | see decl | 12 | 1 | widgets/message/failed_send_retry.dart:59 | 10 |
| `setActiveConversationIdForTest` | see decl | 31 | 1 | none | 30 |
| `setComposerFocusRequest` | see decl | 4 | 1 | widgets/input/chat_input_bar.dart:172, widgets/input/chat_input_bar.dart:196 | 1 |
| `setConversationsProvider` | see decl | 41 | 1 | screens/conversations_screen.dart:283 | 39 |
| `setCurrentUserId` | see decl | 45 | 1 | providers/connection_provider.dart:376 | 43 |
| `setEmitCallback` | see decl | 29 | 1 | providers/connection_provider.dart:633 | 27 |
| `setEncryptionProvider` | see decl | 27 | 1 | screens/conversations_screen.dart:282 | 25 |
| `setIncomingMessageSoundEnabledForTest` | see decl | 34 | 1 | none | 33 |
| `setIsRecordingVoice` | see decl | 7 | 1 | widgets/input/recording_controller.dart:293, widgets/input/recording_controller.dart:515, widgets/input/recording_controller.dart:572, widgets/input/recording_controller.dart:688 | 2 |
| `setMediaCryptoForTest` | see decl | 4 | 1 | none | 3 |
| `setToken` | see decl | 36 | 1 | providers/connection/connection_provider.lifecycle.dart:133, providers/connection_provider.dart:377 | 33 |
| `showPingEffect` | see decl | 6 | 1 | screens/chat_detail_screen.dart:360 | 4 |

### Other public members that read or write fields (non-ForTest), with external lib users

| member | declared | fields touched | external lib users (files) | tests |
|---|---|---|---|---|
| `applyStoredBoxLastMessages` | box_local_rows.dart:327 | `_conversationsProvider`, `_currentUserId`, `_deletedMessageIds`, `_encryptionProvider`, `_isDisposed` | 1: providers/connection_provider.dart | 8 |
| `beginEditMessage` | MAIN:989 | `_composerFocusRequest`, `_editingMessage`, `_replyingToMessage` | 1: widgets/message/chat_message_bubble.dart | 12 |
| `boxActionFailures` | MAIN:606 | `_boxActionFailures` | 1: screens/chat_detail_screen.dart | 1 |
| `boxFriendPending` | box_friend_read.dart:552 | `boxFriends`, `boxOutbox` | 1: screens/chat_detail_screen.dart | 2 |
| `boxMediaCiphertext` | MAIN:930 | `_currentUserId`, `boxMedia` | 1: widgets/message/box_media_source.dart | 2 |
| `cachedFriendLiveDevices` | box_friend_read.dart:523 | `_encryptionProvider` | 1: providers/connection_provider.dart | 2 |
| `cachedMessagesFor` | history.dart:21 | `_conversationCache` | 3: screens/chat_detail_screen.dart, screens/user_card_screen.dart, widgets/user_card/shared_media_section.dart | 5 |
| `calmHoldState` | box.dart:469 | `_calmHolds` | 2: screens/chat_detail_screen.dart, screens/conversations_screen.dart | 29 |
| `cancelEditMessage` | MAIN:997 | `_editingMessage` | 2: widgets/input/chat_input_bar.dart, widgets/input/chat_input_bar/send.dart | 0 |
| `clearAll` | MAIN:1128 | `_boxHeld`, `_boxLists`, `_boxMediaBodies`, `_boxPaused`, `_boxReadReported`, `_boxSeenMarked`, `_boxSessionEpoch`, `_boxTempIds`, `_boxTypingSentAt`, `_boxUnsaved`, `_boxUnsentTempIds`, `_calmHolds`, `_conversationCache`, `_currentUserId`, `_decryptChainBySender`, `_deletedMessageIds`, `_editingMessage`, `_emittedSendTempIds`, `_encryptionProvider`, `_identityRefusedSendTempIds`, `_identityResetRebuildNotified`, `_messages`, `_partnerRecordingVoice`, `_pendingEdits`, `_pingEffectFiredIds`, `_profileFilesChecked`, `_profileSent`, `_rebuildRequestedPeers`, `_replyingToMessage`, `_sendTokenByTempId`, `_showPingEffect`, `_staleViewsAnswered`, `_tokenForReconnect`, `_typingStatus`, `_typingTimers`, `boxCatchUp` | 2: providers/connection/connection_provider.box.dart, providers/connection_provider.dart | 8 |
| `clearMessages` | MAIN:1182 | `_messages`, `_openConversationId` | 1: screens/chat_detail_screen.dart | 10 |
| `clearPingEffect` | MAIN:1006 | `_pingEffectConsumerDisposed`, `_showPingEffect` | 1: screens/chat_detail_screen.dart | 0 |
| `clearReplyingTo` | MAIN:980 | `_replyingToMessage` | 1: widgets/input/chat_input_bar.dart | 0 |
| `confirmCalmHold` | box.dart:475 | `_calmHolds`, `_encryptionProvider` | 2: screens/chat_detail/scroll.dart | 8 |
| `consumeBoxEntry` | box.dart:20 | `_boxPaused`, `_currentUserId` | 1: providers/connection_provider.dart | 50 |
| `currentUserId` | MAIN:697 | `_currentUserId` | 1: widgets/audio/playback_controller.dart | 0 |
| `declineBoxFriendRequest` | first_contact_accept.dart:232 | `boxFirstContact`, `onBoxContactsChanged` | 1: providers/connection_provider.dart | 2 |
| `deleteMessage` | actions.dart:38 | `_boxUnsentTempIds`, `_conversationCache`, `_currentUserId`, `_encryptionProvider`, `_messages`, `_ramWaiting`, `_userDeletedTempIds` | 4: widgets/message/chat_message_bubble.dart, widgets/message/voice_message_content.dart | 38 |
| `dispose` | MAIN:1209 | `_boxActionFailures`, `_boxLists`, `_boxPaused`, `_incomingSound`, `_isDisposed`, `_pingEffectConsumerDisposed`, `boxCatchUp`, `countdownTickNotifier` | 62: providers/auth_provider.dart, providers/connection_provider.dart, providers/encryption_provider.dart, providers/friends_provider.dart, providers/passcode_provider.dart, screens/chat_detail_screen.dart … | 486 |
| `editMessage` | actions.dart:74 | `_conversationCache`, `_conversationsProvider`, `_currentUserId`, `_messages`, `_pendingEdits` | 2: widgets/input/chat_input_bar/send.dart | 16 |
| `editingMessage` | MAIN:695 | `_editingMessage` | 6: widgets/input/chat_input_bar.dart, widgets/input/chat_input_bar/send.dart | 14 |
| `emitTyping` | send.dart:546 | `_conversationsProvider`, `_currentUserId` | 1: widgets/input/chat_input_bar.dart | 8 |
| `encryptForFriend` | box_friend_read.dart:375 | `_encryptionProvider` | 1: providers/connection_provider.dart | 4 |
| `encryptForOwnDevice` | box_sibling_read.dart:382 | `_currentUserId`, `_encryptionProvider` | 1: providers/connection_provider.dart | 8 |
| `endBoxFriendship` | first_contact_end.dart:23 | `boxFirstContact`, `boxFriends`, `boxOutbox` | 1: providers/connection_provider.dart | 2 |
| `friendLiveDevices` | box_friend_read.dart:508 | `_encryptionProvider` | 1: providers/connection_provider.dart | 1 |
| `friendRevokedDevices` | box_friend_read.dart:200 | `_encryptionProvider` | 1: providers/connection_provider.dart | 1 |
| `friendSessionUsable` | box_friend_read.dart:533 | `_encryptionProvider` | 1: providers/connection_provider.dart | 5 |
| `getMessages` | history.dart:70 | `_messages` | 3: screens/chat_detail_screen.dart, utils/chat_resume_reassert.dart | 14 |
| `hasCalmHold` | MAIN:236 | `_calmHolds` | 1: providers/connection_provider.dart | 4 |
| `isDisposed` | MAIN:1205 | `_isDisposed` | 1: screens/chat_detail_screen.dart | 1 |
| `isPartnerRecordingVoice` | MAIN:899 | `_partnerRecordingVoice` | 1: screens/chat_detail/header.dart | 6 |
| `isPartnerTyping` | MAIN:896 | `_typingStatus` | 2: screens/chat_detail/header.dart, screens/conversations_screen.dart | 8 |
| `keepSibling` | box_alive.dart:41 | `_isDisposed`, `boxAlive` | 1: screens/conversations_screen.dart | 1 |
| `kickSendPump` | box_pump.dart:75 | `_boxSendSeq`, `_currentUserId`, `_isDisposed`, `_pumpAgain`, `_pumping` | 2: providers/connection_provider.dart | 22 |
| `loadCachedMessages` | history.dart:27 | `_conversationCache`, `_messages` | 3: screens/chat_detail_screen.dart, utils/chat_resume_reassert.dart | 10 |
| `lookupBoxPeerList` | first_contact_friend.dart:88 | `_encryptionProvider`, `boxFirstContact`, `lookupHandle` | 1: providers/connection_provider.dart | 1 |
| `lookupFriendAddresses` | first_contact_friend.dart:134 | `_encryptionProvider` | 1: providers/connection_provider.dart | 1 |
| `markConversationRead` | actions.dart:26 | `_conversationsProvider` | 1: screens/main_shell.dart | 9 |
| `messageById` | MAIN:743 | `_messages` | 1: screens/chat_detail/scroll.dart | 0 |
| `messages` | MAIN:692 | `_messages` | 9: screens/chat_detail/scroll.dart, screens/chat_detail_screen.dart, widgets/input/chat_input_bar.dart, widgets/message/chat_message_bubble.dart, widgets/message/media_gallery.dart, widgets/message/video_fullscreen_view.dart … | 196 |
| `onBoxReadsIdle` | box_receipts.dart:51 | `_boxOwedDue`, `boxOwedRandom` | 1: providers/connection_provider.dart | 22 |
| `onConnect` | MAIN:1043 | `_boxHeld`, `_boxLists`, `_boxMediaBodies`, `_boxReadReported`, `_boxSeenMarked`, `_boxSessionEpoch`, `_boxTempIds`, `_boxTypingSentAt`, `_boxUnsaved`, `_boxUnsentTempIds`, `_calmHolds`, `_deletedMessageIds`, `_editingMessage`, `_emittedSendTempIds`, `_identityRefusedSendTempIds`, `_identityResetRebuildNotified`, `_messages`, `_partnerRecordingVoice`, `_pendingEdits`, `_pingEffectFiredIds`, `_profileFilesChecked`, `_profileSent`, `_ramWaiting`, `_rebuildRequestedPeers`, `_replyingToMessage`, `_sendNeverGoes`, `_sendTokenByTempId`, `_staleViewsAnswered`, `_typingStatus`, `_typingTimers` | 1: providers/connection_provider.dart | 51 |
| `onConversationsRemovedForUser` | events.dart:46 | `_conversationCache`, `_messages` | 2: providers/connection_provider.dart, screens/conversations_screen.dart | 4 |
| `onDeviceListInvalidated` | MAIN:411 | `_boxLists`, `_currentUserId` | 1: providers/connection_provider.dart | 4 |
| `onDisconnect` | MAIN:1118 | `_typingTimers` | 1: providers/connection/connection_provider.lifecycle.dart | 0 |
| `onLocalHistoryWiped` | MAIN:1192 | `_conversationCache`, `_conversationsProvider`, `_editingMessage`, `_messages`, `_pendingEdits`, `_replyingToMessage` | 1: screens/privacy_safety_screen.dart | 2 |
| `ownDeviceList` | box_friend_read.dart:212 | `_currentUserId`, `_encryptionProvider` | 1: providers/connection_provider.dart | 1 |
| `ownLiveDevices` | box_sibling_read.dart:418 | `_currentUserId`, `_encryptionProvider` | 1: providers/connection_provider.dart | 4 |
| `refreshBoxDeviceLists` | MAIN:399 | `_boxLists` | 1: providers/connection/connection_provider.box.dart | 51 |
| `removeExpiredMessages` | actions.dart:187 | `_conversationCache`, `_conversationsProvider`, `_messages` | 1: screens/conversations_screen.dart | 1 |
| `removeOwnProfilePhoto` | profile.dart:49 | `profilePhotos` | 1: screens/user_card_photo_actions.dart | 2 |
| `replyingToMessage` | MAIN:694 | `_replyingToMessage` | 3: widgets/input/chat_input_bar.dart, widgets/input/chat_input_bar/send.dart | 13 |
| `retryFailedMessage` | send.dart:561 | `_conversationsProvider`, `_currentUserId`, `_messages` | 1: widgets/message/failed_send_retry.dart | 32 |
| `sealAccountGoodbyes` | first_contact_end.dart:131 | `boxFirstContact`, `boxOutbox` | 1: screens/settings_screen.dart | 7 |
| `sendAntiQuantumNote` | send.dart:477 | `_api`, `_conversationsProvider`, `_tokenForReconnect` | 1: widgets/chat_action_tiles.dart | 0 |
| `sendBoxChatTimer` | first_contact_friend.dart:15 | `_currentUserId`, `_timerOwed`, `boxFriends`, `boxOutbox` | 1: providers/connection_provider.dart | 7 |
| `sendBoxFriendRequest` | first_contact.dart:54 | `_currentUserId`, `_encryptionProvider`, `boxFirstContact`, `boxFriends`, `boxOutbox`, `onBoxContactsChanged` | 1: providers/connection_provider.dart | 30 |
| `sendFileMessage` | send.dart:423 | `_conversationsProvider`, `_currentUserId`, `_messages` | 1: widgets/input/attachment_handler.dart | 4 |
| `sendGif` | send.dart:359 | `_conversationsProvider`, `_currentUserId`, `_messages` | 1: widgets/chat_action_tiles.dart | 2 |
| `sendImageMessage` | send.dart:121 | `_conversationsProvider`, `_currentUserId`, `_messages` | 1: widgets/input/attachment_handler.dart | 14 |
| `sendMessage` | send.dart:22 | `_conversationsProvider`, `_currentUserId`, `_messages`, `_replyingToMessage`, `_tempIdSeq` | 3: widgets/input/chat_input_bar/send.dart | 34 |
| `sendPing` | send.dart:81 | `_conversationsProvider`, `_currentUserId`, `_messages`, `_showPingEffect`, `_tempIdSeq` | 1: widgets/chat_action_tiles.dart | 4 |
| `sendRefusedForIdentity` | MAIN:218 | `_identityRefusedSendTempIds` | 1: widgets/message/failed_send_retry.dart | 10 |
| `sendVideoMessage` | send.dart:282 | `_conversationsProvider`, `_currentUserId`, `_messages` | 1: widgets/input/attachment_handler.dart | 9 |
| `sendVoiceMessage` | send.dart:190 | `_conversationsProvider`, `_currentUserId`, `_messages` | 1: widgets/input/chat_input_bar/send.dart | 10 |
| `sendWaitReason` | box_pump.dart:51 | `_currentUserId` | 1: widgets/message/failed_send_retry.dart | 7 |
| `setComposerFocusRequest` | MAIN:968 | `_composerFocusRequest` | 2: widgets/input/chat_input_bar.dart | 1 |
| `setConversationsProvider` | MAIN:939 | `_conversationsProvider` | 1: screens/conversations_screen.dart | 39 |
| `setCurrentUserId` | MAIN:953 | `_currentUserId` | 1: providers/connection_provider.dart | 43 |
| `setEmitCallback` | MAIN:948 | `_emit` | 1: providers/connection_provider.dart | 27 |
| `setEncryptionProvider` | MAIN:911 | `_encryptionProvider` | 1: screens/conversations_screen.dart | 25 |
| `setIsRecordingVoice` | MAIN:903 | `isRecordingVoice` | 4: widgets/input/recording_controller.dart | 2 |
| `setOwnProfilePhoto` | profile.dart:38 | `profilePhotoScaler`, `profilePhotos` | 1: screens/user_card_photo_actions.dart | 6 |
| `setReplyingTo` | MAIN:972 | `_composerFocusRequest`, `_replyingToMessage` | 4: widgets/message/chat_message_bubble.dart, widgets/message/voice_message_content.dart | 26 |
| `setToken` | MAIN:958 | `_tokenForReconnect` | 2: providers/connection/connection_provider.lifecycle.dart, providers/connection_provider.dart | 33 |
| `showPingEffect` | MAIN:696 | `_showPingEffect` | 1: screens/chat_detail_screen.dart | 4 |
| `siblingToUnlink` | box_alive.dart:22 | `_currentUserId`, `_encryptionProvider`, `boxAlive` | 2: screens/conversations_screen.dart | 6 |
| `unpinMessage` | actions.dart:161 | `_conversationsProvider` | 1: screens/chat_detail/scroll.dart | 1 |

Public members with NO non-test lib user (only tests or only in-library): `catchUpTick`, `hasCachedMessages`, `siblingLastHeardAt`, `syncOwnPhoto`.

### Injection map (who sets the injected fields in app code)

- `ConversationsScreen.initState` (`conversations_screen.dart:282-283,290`): `setEncryptionProvider`, `setConversationsProvider`, `receiptsAndTyping = () => settings.receiptsAndTyping`.
- `ConnectionProvider.connect` (`connection_provider.dart:376-377`): `setCurrentUserId`, `setToken`; `:633` `setEmitCallback`; `:602-608` cascade `boxOutbox/boxSiblings/boxFriends/boxFirstContact/boxMedia/profilePhotos`; `:614` `boxAlive = BoxSiblingAlive(...)`; `:699-702` `lookupHandle`, `onBoxContactsChanged`, `onBoxFriendshipMade`, `onBoxFriendshipEnded`. `connection_provider.lifecycle.dart:133` `setToken` on token refresh.
- `ConnectionProvider._unwireBox` (`connection/connection_provider.box.dart:208-216`, called at box.dart:66 and :168) nulls `boxOutbox, boxSiblings, boxFriends, boxFirstContact, boxMedia, profilePhotos` only. It does NOT null `boxAlive` (set connection_provider.dart:614), `lookupHandle`, `onBoxContactsChanged`, `onBoxFriendshipMade`, `onBoxFriendshipEnded`.
- `ChatInputBar` (`widgets/input/chat_input_bar.dart:172` set, `:196` set to null in dispose): `setComposerFocusRequest`.
- Reverse injections (MessagingProvider sets members of others): `setEncryptionProvider` assigns `ep.onBoxMediaDestroyed = _forgetBoxMedia` (MAIN:914); `setConversationsProvider` assigns `cp.onClientVisible = _reportShownBoxChatRead` (MAIN:943). Not fields of this class.

## Field x file matrix

Cell: `R` reads only, `W` writes only, `RW` both, `.` untouched. Column key (number = column): 0=MAIN; 1=actions; 2=box; 3=box_actions; 4=box_alive; 5=box_friend_read; 6=box_local_rows; 7=box_media_send; 8=box_pump; 9=box_receipts; 10=box_relay; 11=box_resend; 12=box_send; 13=box_sibling_read; 14=box_store; 15=box_sync; 16=decrypt; 17=events; 18=first_contact; 19=first_contact_accept; 20=first_contact_end; 21=first_contact_friend; 22=first_contact_receive; 23=first_contact_relay; 24=history; 25=profile; 26=send. Column 0 is the main file (reset code, getters, injectors, helpers). Writes via alias are counted only where spelled on the field name (plus the hand-added alias rows above).

| field | 0 | 1 | 2 | 3 | 4 | 5 | 6 | 7 | 8 | 9 | 10 | 11 | 12 | 13 | 14 | 15 | 16 | 17 | 18 | 19 | 20 | 21 | 22 | 23 | 24 | 25 | 26 | parts |
|---|---|---|---|---|---|---|---|---|---|---|---|---|---|---|---|---|---|---|---|---|---|---|---|---|---|---|---|---|
| `_api` | . | . | . | . | . | . | . | . | . | . | . | . | . | . | . | . | . | . | . | . | . | . | . | . | . | . | R | 1 |
| `_mediaCrypto` | W | . | . | . | . | . | . | R | . | . | . | . | . | . | . | . | . | . | . | . | . | . | . | . | . | . | . | 1 |
| `_emit` | W | . | . | . | . | . | . | . | . | . | . | . | . | . | . | . | R | . | . | . | . | . | . | . | . | . | . | 1 |
| `_encryptionProvider` | RW | R | R | R | R | R | R | . | R | R | R | R | R | R | R | R | R | R | R | R | . | R | R | R | . | R | R | 23 |
| `_conversationsProvider` | RW | R | R | R | . | . | R | R | R | R | . | R | R | . | R | R | . | R | . | R | . | R | . | . | R | R | R | 17 |
| `_tokenForReconnect` | W | . | . | . | . | . | . | . | . | . | . | . | . | . | . | . | . | . | . | . | . | . | . | . | . | . | R | 1 |
| `_currentUserId` | RW | R | R | R | R | R | R | R | R | R | R | . | R | R | R | R | R | . | R | . | . | R | R | . | R | R | R | 21 |
| `_activeConversationIdOverrideForTest` | RW | . | . | . | . | . | . | . | . | . | . | . | . | . | . | . | . | . | . | . | . | . | . | . | . | . | . | 0 |
| `_delayedRetryTimer` | . | . | . | . | . | . | . | . | . | . | . | . | . | . | . | . | . | . | . | . | . | . | . | . | . | . | W | 1 |
| `_delayedRetryTempId` | . | . | . | . | . | . | . | . | . | . | . | . | . | . | . | . | . | . | . | . | . | . | . | . | . | . | RW | 1 |
| `_identityResetRebuildNotified` | W | . | . | . | . | . | . | . | . | . | . | . | . | . | . | . | W | . | . | . | . | . | . | . | . | . | . | 1 |
| `_rebuildRequestedPeers` | W | . | W | . | . | . | . | . | . | . | . | . | . | . | . | . | W | . | . | . | . | . | . | . | . | . | . | 2 |
| `_emittedSendTempIds` | W | . | . | . | . | . | . | . | R | . | . | . | . | . | . | . | . | . | . | . | . | . | . | . | . | . | W | 2 |
| `_identityRefusedSendTempIds` | RW | . | . | . | . | . | . | . | . | . | . | . | . | . | . | . | . | . | . | . | . | . | . | . | . | . | W | 1 |
| `_pumping` | W | . | . | . | . | . | . | . | RW | . | . | . | . | . | . | . | . | . | . | . | . | . | . | . | . | . | . | 1 |
| `_pumpAgain` | W | . | . | . | . | . | . | . | RW | . | . | . | . | . | . | . | . | . | . | . | . | . | . | . | . | . | . | 1 |
| `_pumpOwned` | W | . | . | . | . | . | . | R | RW | . | . | . | . | . | . | . | . | . | . | . | . | . | . | . | . | . | R | 3 |
| `_ramWaiting` | W | W | . | . | . | . | . | . | RW | . | . | . | . | . | . | . | . | . | . | . | . | . | . | . | . | . | . | 2 |
| `_sendNeverGoes` | W | . | . | . | . | . | . | W | W | . | . | . | W | . | . | . | . | . | . | . | . | . | . | . | . | . | W | 4 |
| `_timerOwed` | W | . | . | . | . | . | . | . | RW | . | . | . | . | . | . | . | . | . | . | . | . | W | . | . | . | . | . | 2 |
| `_userDeletedTempIds` | W | W | . | . | . | . | . | . | R | . | . | . | . | . | . | . | . | . | . | . | . | . | . | . | . | . | . | 2 |
| `_boxResendDue` | W | . | . | . | . | . | . | . | RW | . | . | W | . | . | . | . | . | . | . | . | . | . | . | . | . | . | . | 2 |
| `_boxSendSeq` | . | . | . | . | . | . | . | . | R | . | . | . | . | . | . | . | . | . | . | . | . | . | . | . | . | . | W | 2 |
| `_boxSentSeq` | W | . | . | . | . | . | . | . | . | . | . | R | W | . | . | . | . | . | . | . | . | . | . | . | . | . | . | 2 |
| `_sendTokenByTempId` | W | . | . | . | . | . | RW | . | W | . | . | . | . | . | . | . | . | . | . | . | . | . | . | . | . | . | W | 3 |
| `_boxTempIds` | RW | . | . | . | . | . | W | . | W | . | . | . | W | . | . | . | . | . | . | . | . | . | . | . | . | . | . | 3 |
| `_boxInFlight` | . | . | . | . | . | . | R | W | RW | . | . | . | W | . | . | . | . | . | . | . | . | . | . | . | . | . | . | 4 |
| `_boxUnsentTempIds` | W | W | . | . | . | . | W | . | RW | . | . | . | W | . | . | . | . | . | . | . | . | . | . | . | . | . | . | 4 |
| `_announcingOwnList` | . | . | . | . | . | RW | . | . | . | . | . | . | . | . | . | . | . | . | . | . | . | . | . | . | . | . | . | 1 |
| `_staleViewsAnswered` | W | . | . | . | . | W | . | . | . | . | . | . | . | . | . | . | . | . | . | . | . | . | . | . | . | . | . | 1 |
| `_boxLists` | W | . | . | . | R | W | . | . | . | . | . | . | R | . | . | R | . | . | . | . | . | . | . | . | . | . | . | 4 |
| `_decryptChainBySender` | RW | . | . | . | . | . | . | . | . | . | . | . | . | . | . | . | . | . | . | . | . | . | . | . | . | . | . | 0 |
| `_tempIdSeq` | W | . | . | . | . | . | W | . | . | . | . | . | . | . | . | . | . | . | . | . | . | . | . | . | . | . | W | 2 |
| `_tempIdMint` | W | . | . | . | . | . | . | . | . | . | . | . | . | . | . | . | . | . | . | . | . | . | . | . | . | . | . | 0 |
| `_messages` | RW | RW | . | RW | . | . | RW | RW | RW | R | . | . | . | . | RW | . | . | RW | . | . | . | . | . | . | RW | . | RW | 10 |
| `_openConversationId` | W | . | R | . | . | . | R | . | . | R | . | . | R | . | R | R | . | . | . | . | . | . | . | . | RW | . | . | 7 |
| `_conversationCache` | RW | RW | . | RW | . | . | R | . | R | . | . | . | R | . | R | . | . | RW | . | . | . | . | . | . | RW | . | . | 8 |
| `_deletedMessageIds` | W | R | . | R | . | . | R | . | . | . | . | R | . | . | . | . | . | W | . | . | . | . | . | . | R | . | . | 6 |
| `_replyingToMessage` | RW | . | . | . | . | . | . | . | . | . | . | . | . | . | . | . | . | RW | . | . | . | . | . | . | RW | . | RW | 3 |
| `_editingMessage` | RW | . | . | . | . | . | . | . | . | . | . | . | . | . | . | . | . | RW | . | . | . | . | . | . | RW | . | . | 2 |
| `_pendingEdits` | W | W | . | RW | . | . | . | . | . | . | . | . | . | . | . | . | . | . | . | . | . | . | . | . | . | . | . | 2 |
| `_showPingEffect` | RW | . | . | . | . | . | . | . | . | . | . | . | . | . | W | . | . | . | . | . | . | . | . | . | . | . | W | 2 |
| `_pingEffectFiredIds` | W | . | . | . | . | . | . | . | . | . | . | . | . | . | W | . | . | . | . | . | . | . | . | . | . | . | . | 1 |
| `_boxUnsaved` | W | . | R | RW | . | . | . | . | . | . | R | . | . | R | RW | . | . | . | . | . | . | . | . | . | . | . | . | 5 |
| `_boxSessionEpoch` | RW | . | . | . | . | . | . | . | . | . | . | . | . | . | R | . | . | . | . | . | . | . | . | . | . | . | . | 1 |
| `_boxHeld` | W | . | RW | . | . | . | . | . | . | . | . | . | . | . | . | . | . | . | . | . | . | . | . | . | . | . | . | 1 |
| `_calmHolds` | RW | . | RW | . | . | R | . | . | . | . | . | . | . | . | . | . | . | . | . | . | . | . | . | . | . | . | . | 2 |
| `boxOutbox` | R | . | . | R | R | R | . | R | R | R | R | R | R | . | . | R | . | . | R | . | R | R | . | R | . | R | R | 16 |
| `boxSiblings` | . | . | . | . | . | . | . | . | . | . | . | . | . | R | . | . | . | . | . | . | . | . | . | . | . | . | . | 1 |
| `boxAlive` | . | . | . | . | R | . | . | . | . | . | . | . | . | . | . | . | . | . | . | . | . | . | . | . | . | . | . | 1 |
| `boxFriends` | R | . | R | . | . | R | . | . | R | . | R | . | R | . | R | R | . | . | R | R | R | R | . | . | . | R | . | 12 |
| `boxFirstContact` | . | . | . | . | . | . | . | . | . | . | . | . | . | . | . | . | . | . | R | R | R | R | R | R | . | . | . | 6 |
| `_crossingsInFlight` | . | . | . | . | . | . | . | . | . | . | . | . | . | . | . | . | . | . | R | . | . | . | RW | . | . | . | . | 2 |
| `lookupHandle` | . | . | . | . | . | . | . | . | . | . | . | . | . | . | . | . | . | . | . | R | . | R | . | . | . | . | . | 2 |
| `onBoxContactsChanged` | . | . | . | . | . | . | . | . | . | . | . | . | . | . | . | . | . | . | R | R | R | . | R | . | . | R | . | 5 |
| `onBoxFriendshipMade` | . | . | . | . | . | . | . | . | . | . | . | . | . | . | . | . | . | . | . | R | . | . | . | . | . | . | . | 1 |
| `onBoxFriendshipEnded` | . | . | . | . | . | . | . | . | . | . | . | . | . | . | . | . | . | . | . | . | R | . | . | . | . | . | . | 1 |
| `boxMedia` | R | . | . | R | . | . | R | R | . | . | . | . | . | . | R | . | . | . | . | . | . | . | . | . | . | . | . | 4 |
| `profilePhotos` | . | . | . | . | . | . | . | . | . | . | . | . | . | . | . | . | . | . | . | R | . | . | R | . | . | R | . | 3 |
| `profilePhotoScaler` | . | . | . | . | . | . | . | . | . | . | . | . | . | . | . | . | . | . | . | . | . | . | . | . | . | R | . | 1 |
| `_announcingProfile` | . | . | . | . | . | . | . | . | . | . | . | . | . | . | . | . | . | . | . | . | . | . | . | . | . | RW | . | 1 |
| `_profileAnnounceAgain` | . | . | . | . | . | . | . | . | . | . | . | . | . | . | . | . | . | . | . | . | . | . | . | . | . | RW | . | 1 |
| `_syncingProfile` | . | . | . | . | . | . | . | . | . | . | . | . | . | . | . | . | . | . | . | . | . | . | . | . | . | RW | . | 1 |
| `_profileSyncAgain` | . | . | . | . | . | . | . | . | . | . | . | . | . | . | . | . | . | . | . | . | . | . | . | . | . | RW | . | 1 |
| `_profileFilesChecked` | W | . | . | . | . | . | . | . | . | . | . | . | . | . | . | . | . | . | . | . | . | . | . | . | . | RW | . | 1 |
| `_profileSent` | W | . | . | . | . | . | . | . | . | . | . | . | . | . | . | . | . | . | . | . | . | . | . | . | . | RW | . | 1 |
| `_boxMediaBodies` | W | . | . | . | . | . | . | RW | R | . | . | . | . | . | . | . | . | . | . | . | . | . | . | . | . | . | R | 3 |
| `_boxActionFailures` | RW | . | . | RW | . | . | . | . | . | . | . | . | . | . | . | . | . | . | . | . | . | . | . | . | . | . | . | 1 |
| `_boxActionRetries` | . | . | . | RW | . | . | . | . | . | . | . | . | . | . | . | . | . | . | . | . | . | . | . | . | . | . | . | 1 |
| `_boxActionSends` | . | . | . | RW | . | . | . | . | . | . | . | . | . | . | . | . | . | . | . | . | . | . | . | . | . | . | . | 1 |
| `_boxActionSendSeq` | . | . | . | W | . | . | . | . | . | . | . | . | W | . | . | . | . | . | . | . | . | . | . | . | . | . | . | 2 |
| `_boxPaused` | W | . | W | . | R | . | . | . | . | . | W | . | RW | . | . | R | . | . | . | . | . | . | . | . | . | R | . | 6 |
| `receiptsAndTyping` | . | . | . | . | . | . | . | . | . | R | . | . | . | . | . | . | . | . | . | . | . | . | . | . | . | . | . | 1 |
| `boxOwedRandom` | . | . | . | . | . | . | . | . | . | R | . | . | . | . | . | . | . | . | . | . | . | . | . | . | . | . | . | 1 |
| `_boxOwedTimer` | . | . | . | . | . | . | . | . | . | W | . | . | . | . | . | . | . | . | . | . | . | . | . | . | . | . | . | 1 |
| `_boxOwedDue` | . | . | . | . | . | . | . | . | W | RW | . | . | . | . | . | . | . | . | . | . | . | . | . | . | . | . | . | 2 |
| `_boxOwedFlushing` | . | . | . | . | . | . | . | . | . | W | . | . | . | . | . | . | . | . | . | . | . | . | . | . | . | . | . | 1 |
| `_boxOwedRerun` | . | . | . | . | . | . | . | . | . | W | . | . | . | . | . | . | . | . | . | . | . | . | . | . | . | . | . | 1 |
| `_boxReadReported` | W | . | . | . | . | . | . | . | . | RW | . | . | . | . | . | . | . | . | . | . | . | . | . | . | . | . | . | 1 |
| `_boxSeenMarked` | W | . | . | . | . | . | RW | . | . | . | . | . | . | . | . | . | . | . | . | . | . | . | . | . | . | . | . | 1 |
| `_boxTypingSentAt` | W | . | . | . | . | . | . | . | . | RW | . | . | . | . | . | . | . | . | . | . | . | . | . | . | . | . | . | 1 |
| `_boxVoiceResends` | . | . | . | . | . | . | . | . | . | RW | . | . | . | . | . | . | . | . | . | . | . | . | . | . | . | . | . | 1 |
| `_boxVoiceTimers` | . | . | . | . | . | . | . | . | . | RW | . | . | . | . | . | . | . | . | . | . | . | . | . | . | W | . | . | 2 |
| `_pingEffectConsumerDisposed` | RW | . | . | . | . | . | . | . | . | . | . | . | . | . | . | . | . | . | . | . | . | . | . | . | . | . | . | 0 |
| `_incomingSound` | RW | . | R | . | . | . | . | . | . | . | . | . | . | . | R | . | . | . | . | . | . | . | . | . | . | . | . | 2 |
| `boxHiddenNotifier` | . | . | R | . | . | . | . | . | . | . | . | . | . | . | R | . | . | . | . | . | . | . | . | . | . | . | . | 2 |
| `boxCatchUp` | W | . | . | . | . | . | . | . | . | . | . | . | . | . | . | RW | . | . | . | . | . | . | . | . | . | . | . | 1 |
| `_typingStatus` | RW | . | . | . | . | . | . | . | . | W | . | . | . | . | . | . | . | . | . | . | . | . | . | . | RW | . | . | 2 |
| `_typingTimers` | RW | . | . | . | . | . | . | . | . | W | . | . | . | . | . | . | . | . | . | . | . | . | . | . | W | . | . | 2 |
| `_partnerRecordingVoice` | RW | . | . | . | . | . | . | . | . | W | . | . | . | . | . | . | . | . | . | . | . | . | . | . | W | . | . | 2 |
| `countdownTickNotifier` | W | . | . | . | . | . | . | . | . | . | . | . | . | . | . | . | . | . | . | . | . | . | . | . | . | . | . | 0 |
| `isRecordingVoice` | W | . | . | . | . | . | . | . | . | . | . | . | . | . | . | . | . | . | . | . | . | . | . | . | . | . | . | 0 |
| `_composerFocusRequest` | RW | . | . | . | . | . | . | . | . | . | . | . | . | . | . | . | . | . | . | . | . | . | . | . | . | . | . | 0 |
| `_isDisposed` | RW | . | . | . | R | . | R | . | R | R | . | . | . | . | . | R | . | . | . | . | . | . | . | . | . | R | . | 6 |

## Clusters (candidate module-owned state)

Definition: touched in the library by exactly one part file, or only by part files of one named group (main file ignored, since it holds declarations, resets, getters). "Part files" counts only the 26 parts. A cluster is a candidate; the evidence is the matrix row (all uses listed under Writers and readers).

### Single part file

| part | fields | notes |
|---|---|---|
| `box_receipts` | `receiptsAndTyping`, `boxOwedRandom`, `_boxOwedTimer`, `_boxOwedFlushing`, `_boxOwedRerun`, `_boxReadReported`, `_boxTypingSentAt`, `_boxVoiceResends` | receipts/typing/voice timers and throttles; `receiptsAndTyping` and `boxOwedRandom` injected/seam |
| `profile` | `profilePhotoScaler`, `_announcingProfile`, `_profileAnnounceAgain`, `_syncingProfile`, `_profileSyncAgain`, `_profileFilesChecked`, `_profileSent` | the whole profile-photo announce/sync latch set (6 latches) plus the `profilePhotoScaler` seam |
| `send` | `_api`, `_tokenForReconnect`, `_delayedRetryTimer`, `_delayedRetryTempId`, `_identityRefusedSendTempIds` | `_api`, token, delayed retry; `_identityRefusedSendTempIds` also readable via public `sendRefusedForIdentity` |
| `box_actions` | `_boxActionFailures`, `_boxActionRetries`, `_boxActionSends` | box action retry/failure state; `_boxPaused` is NOT in this group (6 files) |
| `decrypt` | `_emit`, `_identityResetRebuildNotified` |  |
| `box_pump` | `_pumping`, `_pumpAgain` |  |
| `box_friend_read` | `_announcingOwnList`, `_staleViewsAnswered` |  |
| `box_store` | `_pingEffectFiredIds`, `_boxSessionEpoch` |  |
| `box_media_send` | `_mediaCrypto` |  |
| `box` | `_boxHeld` |  |
| `box_sibling_read` | `boxSiblings` |  |
| `box_alive` | `boxAlive` |  |
| `first_contact_accept` | `onBoxFriendshipMade` |  |
| `first_contact_end` | `onBoxFriendshipEnded` |  |
| `box_local_rows` | `_boxSeenMarked` |  |
| `box_sync` | `boxCatchUp` |  |

### One group of part files (>= 2 files)

| group | fields | files touching |
|---|---|---|
| pump+resend | `_boxResendDue` | box_pump, box_resend |
| history+actions+events | `_editingMessage` | events, history |
| box inbound (box, store, relay, friend_read, sibling_read, alive, sync) | `_calmHolds` | box, box_friend_read |
| box inbound (box, store, relay, friend_read, sibling_read, alive, sync) | `_incomingSound` | box, box_store |
| box inbound (box, store, relay, friend_read, sibling_read, alive, sync) | `boxHiddenNotifier` | box, box_store |
| first_contact* | `boxFirstContact` | first_contact, first_contact_accept, first_contact_end, first_contact_friend, first_contact_receive, first_contact_relay |
| first_contact* | `_crossingsInFlight` | first_contact, first_contact_receive |
| first_contact* | `lookupHandle` | first_contact_accept, first_contact_friend |
| box outbound (box_send, media_send, actions) | `_boxActionSendSeq` | box_actions, box_send |

### Main file only (no part file touches it)

`_activeConversationIdOverrideForTest`, `_decryptChainBySender`, `_tempIdMint`, `_pingEffectConsumerDisposed`, `countdownTickNotifier`, `isRecordingVoice`, `_composerFocusRequest`. All are test seams, a counter, a dispose latch, or fields reached through the main file's own setters/getters (`_composerFocusRequest`, `isRecordingVoice`, `countdownTickNotifier` are read by widgets, not by parts).

### Spread over several groups (not clusters)

`_encryptionProvider`, `_conversationsProvider`, `_currentUserId`, `_rebuildRequestedPeers`, `_emittedSendTempIds`, `_pumpOwned`, `_ramWaiting`, `_sendNeverGoes`, `_timerOwed`, `_userDeletedTempIds`, `_boxSendSeq`, `_boxSentSeq`, `_sendTokenByTempId`, `_boxTempIds`, `_boxInFlight`, `_boxUnsentTempIds`, `_boxLists`, `_tempIdSeq`, `_messages`, `_openConversationId`, `_conversationCache`, `_deletedMessageIds`, `_replyingToMessage`, `_pendingEdits`, `_showPingEffect`, `_boxUnsaved`, `boxOutbox`, `boxFriends`, `onBoxContactsChanged`, `boxMedia`, `profilePhotos`, `_boxMediaBodies`, `_boxPaused`, `_boxOwedDue`, `_boxVoiceTimers`, `_typingStatus`, `_typingTimers`, `_partnerRecordingVoice`, `_isDisposed` (39 fields).

## Hub fields (touched by >= 5 part files)

Ranked by number of part files, then by total sites (R+W, all 27 files; declaration excluded).

| rank | field | part files | sites | W sites | cat |
|---|---|---|---|---|---|
| 1 | `_encryptionProvider` | 23 | 98 | 1 | a |
| 2 | `_currentUserId` | 21 | 105 | 2 | a |
| 3 | `_conversationsProvider` | 17 | 78 | 1 | a |
| 4 | `boxOutbox` | 16 | 30 | 0 | a |
| 5 | `boxFriends` | 12 | 20 | 0 | a |
| 6 | `_messages` | 10 | 95 | 39 | b |
| 7 | `_conversationCache` | 8 | 31 | 12 | e |
| 8 | `_openConversationId` | 7 | 12 | 2 | c |
| 9 | `_isDisposed` | 6 | 24 | 1 | d |
| 10 | `_boxPaused` | 6 | 13 | 8 | c |
| 11 | `_deletedMessageIds` | 6 | 12 | 3 | c |
| 12 | `boxFirstContact` | 6 | 11 | 0 | a |
| 13 | `_boxUnsaved` | 5 | 15 | 8 | c |
| 14 | `onBoxContactsChanged` | 5 | 11 | 0 | a |

Ranked by sites instead: `_currentUserId` 105, `_encryptionProvider` 98, `_messages` 95, `_conversationsProvider` 78, `_conversationCache` 31, `boxOutbox` 30, `_isDisposed` 24, `boxFriends` 20, `_boxUnsaved` 15, `_boxPaused` 13, `_openConversationId` 12, `_deletedMessageIds` 12, `boxFirstContact` 11, `onBoxContactsChanged` 11.

## Not reset by clearAll (MAIN:1128-1180)

"Reset" = a statement in `clearAll` or in a helper it calls that empties/nulls/zeroes it. 41 fields (list below) have none. Reason column quotes what the code or a comment says; "no comment" means none exists, the reading is mine.

| field | cat | why (code or comment) |
|---|---|---|
| `_api` | a | dependency built once (`late final`), stateless client; no comment |
| `_mediaCrypto` | f | self-built service, test seam; no comment |
| `_emit` | a | injected callback; survives logout, re-set by next connect (connection_provider.dart:633) |
| `_encryptionProvider` | a | injected reference; survives (account switch reuses provider objects); no comment |
| `_conversationsProvider` | a | injected reference; survives; no comment |
| `_activeConversationIdOverrideForTest` | f | test seam |
| `_boxSendSeq` | c | monotonic counter; only compared with `_boxSentSeq` (cleared in `_clearPumpState` MAIN:292); no comment on survival |
| `_boxInFlight` | d | removed in `finally` at box_send:495, box_media_send:147, box_pump:311; no comment on clearAll |
| `_announcingOwnList` | d | released in `finally` box_friend_read:262 |
| `_tempIdSeq` | c | static, process-wide counter; comment MAIN:419-421 "prevents collision"; shared across accounts by design |
| `_tempIdMint` | c | static, process-wide; comment MAIN:424-426 |
| `_openConversationId` | c | reset only by `clearMessages` MAIN:1184 (and `_installChat` history:97). clearAll empties `_messages` but leaves the id. Possible stale id after sign-out [INFERENCE: read as the `?? _openConversationId` fallback at 10 sites: box:585, box_local_rows:30,388, box_receipts:204,238, box_send:488, box_store:159,362, box_sync:425, history:139] |
| `boxOutbox` | a | injected by ConnectionProvider; nulled by `_unwireBox` connection/connection_provider.box.dart:210; in `_releaseAccountState` clearAll is at :160 and `_unwireBox()` at :168, same synchronous body |
| `boxSiblings` | a | nulled by `_unwireBox` box.dart:211 |
| `boxAlive` | a | injected connection_provider.dart:614; NOT nulled by `_unwireBox`: a deliberate survivor or a leak, no comment says which. Holds a store ref (`BoxSiblingAlive(store: contacts)`) |
| `boxFriends` | a | nulled by `_unwireBox` box.dart:212 |
| `boxFirstContact` | a | nulled by `_unwireBox` box.dart:213 |
| `_crossingsInFlight` | d | released in `finally` first_contact_receive:90; entries are Futures |
| `lookupHandle` | a | injected callback; never nulled (connection_provider.dart:699) |
| `onBoxContactsChanged` | a | injected callback; never nulled (connection_provider.dart:700) |
| `onBoxFriendshipMade` | a | injected callback; never nulled (connection_provider.dart:701) |
| `onBoxFriendshipEnded` | a | injected callback; never nulled (connection_provider.dart:702) |
| `boxMedia` | a | nulled by `_unwireBox` box.dart:214 |
| `profilePhotos` | a | nulled by `_unwireBox` box.dart:215 |
| `profilePhotoScaler` | f | test seam |
| `_announcingProfile` | d | released in `finally` profile:136 |
| `_profileAnnounceAgain` | d | reset at loop start profile:122 / :128 |
| `_syncingProfile` | d | released in `finally` profile:83 |
| `_profileSyncAgain` | d | reset at loop start profile:71 / :77 |
| `_boxActionFailures` | b | broadcast stream; closed in `dispose` MAIN:1224, never reset |
| `_boxActionSendSeq` | c | counter; map `_boxActionSends` is cleared (via `_dropBoxActionRetries`), the counter is not |
| `receiptsAndTyping` | a | injected live switch; survives; no comment |
| `boxOwedRandom` | f | test seam |
| `_boxOwedFlushing` | d | released in `finally` box_receipts:173; `_cancelBoxOwedTimer` clears `_boxOwedRerun`/`_boxOwedDue` but not this set |
| `_pingEffectConsumerDisposed` | d | dispose-only latch MAIN:1211 |
| `_incomingSound` | a | service; disposed MAIN:1222 |
| `boxHiddenNotifier` | f | test seam / service, stateless here |
| `countdownTickNotifier` | b | disposed MAIN:1223 |
| `isRecordingVoice` | b | set by `setIsRecordingVoice` (recording_controller.dart:293,515,572,688); no reset anywhere |
| `_composerFocusRequest` | a | registered/cleared by ChatInputBar (chat_input_bar.dart:172/196) |
| `_isDisposed` | d | dispose-only latch MAIN:1210 |

### clearAll versus onConnect(false)

The fresh branch of `onConnect` (MAIN:1044-1087, comment MAIN:1045 "Fresh connect or switch user: clear ALL message state") resets fewer fields than `clearAll`. Reset by `clearAll` and not by `onConnect(false)` (16): `_tokenForReconnect` (clearAll 1177), `_currentUserId` (clearAll 1176), `_pumping` (clearAll 1155 via _clearPumpState), `_pumpAgain` (clearAll 1155 via _clearPumpState), `_pumpOwned` (clearAll 1155 via _clearPumpState), `_timerOwed` (clearAll 1155 via _clearPumpState), `_userDeletedTempIds` (clearAll 1155 via _clearPumpState), `_boxResendDue` (clearAll 1155 via _clearPumpState), `_boxSentSeq` (clearAll 1155 via _clearPumpState), `_decryptChainBySender` (clearAll 1143), `_conversationCache` (clearAll 1130), `_showPingEffect` (clearAll 1142), `_boxActionRetries` (clearAll 1173 via _dropBoxActionRetries), `_boxActionSends` (clearAll 1173 via _dropBoxActionRetries), `_boxPaused` (clearAll 1174), `boxCatchUp` (clearAll 1175).

In app code this difference never shows: `ConnectionProvider.connect` calls `_messagingProvider?.clearAll()` at `connection_provider.dart:364` when `!isReconnect` (`:360`), and then `_messagingProvider?.onConnect(isReconnect)` at `:375`, the only non-test caller of `onConnect` (`lsp references`: 1 lib, 51 test). So on a non-reconnect connect both run, `clearAll` first. `clearAll` has one more lib caller, `_releaseAccountState` (`connection/connection_provider.box.dart:160`). Tests that call `onConnect(false)` alone exercise the smaller set.

`clearAll` is not only a field reset: MAIN:1161-1164 reads `_currentUserId` and calls `_encryptionProvider?.clearBoxUnsent(signedOut)` (comment MAIN:1159-1160, decision 104), then nulls `_currentUserId` (MAIN:1176). Because of the call at `connection_provider.dart:364` this also runs on every non-reconnect connect whose previous `_currentUserId` is non-null [INFERENCE from the two call sites; the flow was not traced].

Reset by a fresh connect and by `clearAll` but kept on reconnect: `_identityResetRebuildNotified`, `_rebuildRequestedPeers`, `_ramWaiting`, `_sendNeverGoes`, `_boxTempIds`, `_boxUnsentTempIds`, `_staleViewsAnswered`, `_messages`, `_deletedMessageIds`, `_pingEffectFiredIds`, `_boxUnsaved`, `_boxSessionEpoch`, `_boxHeld`, `_calmHolds`, `_profileFilesChecked`, `_profileSent`, `_boxMediaBodies`, `_boxOwedTimer`, `_boxOwedDue`, `_boxOwedRerun`, `_boxReadReported`, `_boxSeenMarked`, `_boxTypingSentAt`. Comments give the reason for three of them only: messages kept "to avoid flicker" (MAIN:1089), `_rebuildRequestedPeers` (MAIN:1091-1092), `_pingEffectFiredIds` (MAIN:1076-1077); `_sendTokenByTempId` is filtered, not cleared, on reconnect (MAIN:1105-1109).

## Helper classes and top-level state

| item | declared | state | holder / writers | readers |
|---|---|---|---|---|
| `CalmHold` | box:651 | `identity`,`device`,`ciphertext` final; `firstReceivedAt`, `state` (enum `CalmHoldState` box:646) mutable | built box:431 and MAIN:709 (`seedCalmHoldForTest`); mutated box:439,480,517; held in `_calmHolds` (MAIN:493) | box:426,476-512, `calmHoldState` box:469, `hasCalmHold` MAIN:236 |
| `_BoxActionRetry` | box_actions:93 | final: `seq`,`owner`,`peer`,`message`,`json`,`copyJson`,`since`, `peerDevices`,`siblings` (mutable sets); mutable: `attempts`, `timer`, `running` | built box_actions:405; mutated 306,307,314,320,328,352,353,381,414,415,426,427,443; held in `_boxActionRetries` (MAIN:593) | box_actions:304-381,423-427 |
| `_boxReadEpochKey` | MAIN:147 | zone key object, never reassigned | read MAIN:873 (`_runDecryptSerialized` puts epoch), box_store:294 (`_boxReadStale`) | see left |
| typedef records `_BoxActionTake` box_actions:14, `_BoxMediaBody` box_media_send:9, `_BoxRowAtSend` :20, `_Waiter` box_pump:19, `_ResendRow` box_resend:11, `_BoxRoute` box_send:9, `_SealedGoodbye` first_contact_end:249, `SiblingToUnlink` box_alive:8 | various | immutable records; `_boxMediaBodies` (MAIN:583) and `_ramWaiting` (MAIN:253, anonymous record) hold them | | |
| enums `SendWaitReason` box_pump:8, `_WaiterResult` :27, `_ResendResult` box_resend:292, `_BoxSealFailure` box_send:35, `BoxActionFailure` box_actions:9, `CalmHoldState` box:646 | | no state | | |
| 16 `const` top-level values | see Count reconciliation | constants | | |

Service objects held in fields (state lives inside, not mapped here): `_boxLists` BoxDeviceListRefresh, `_boxPaused` BoxDevicePause, `boxCatchUp` BoxCatchUp, `boxOutbox` BoxOutbox, `boxSiblings` BoxSiblingLink, `boxAlive` BoxSiblingAlive, `boxFriends` BoxFriendLink, `boxFirstContact` BoxFirstContactLink, `boxMedia` BoxMediaFetcher, `profilePhotos` ProfilePhotos, `_incomingSound`, `boxHiddenNotifier`, `_mediaCrypto`, `_api`. Mutating calls on them counted as writers: `reset/refresh/invalidate` (`_boxLists`), `clear/resume/admit/full` (`_boxPaused`), `reset/mayAnswer/forgetAnswer/markImported` (`boxCatchUp`), `add` (`_boxActionFailures`).

## Doc drift

| doc | claim | code now |
|---|---|---|
| `docs/agents/traps.md:109` | `messaging_provider.events.dart:139-141` returns before `_incomingSound.play()` (:174) | `messaging_provider.events.dart` has 158 lines and no `_incomingSound` use; `_incomingSound.play()` is at box:586 and box_store:392 (`rg -n '_incomingSound\.play' frontend/lib/providers`). |
| `frontend/docs/e2e-invariants.md:143` | names `_boxDeliveredOwed` beside `MessagingBoxReceipts` | no such symbol in `frontend/lib` (rg: 0 hits). The RAM field for owed arrival confirmations is `_boxOwedDue` (MAIN:629). |
| `frontend/docs/e2e-invariants.md:77` | while `_boxInFlight` is set, `markSendingMessagesFailed` leaves the row alone | `markSendingMessagesFailed` does not exist in `frontend/lib` (rg: 0 hits). `_boxInFlight` is still added at box_send:305, box_media_send:55, box_pump:358. |
| `docs/agents/traps.md:258` | "`retireFirstContact` on a failed send waits for a crossing in flight (`_crossingsInFlight`)" | the wait is `await _crossingsInFlight[userId]` in `_retireUnansweredRequest` first_contact:219, before `link.retireFirstContact(userId)` first_contact:223. Minor: the doc names the callee. |
| MAIN:1045 (code comment) | "Fresh connect or switch user: clear ALL message state" | the branch leaves 16 fields that `clearAll` resets (section "clearAll versus onConnect(false)"), among them `_conversationCache`, whose own doc (MAIN:445-446) says "Cleared only on logout (clearAll)". |

Checked and consistent: `e2e-invariants.md:75` (`_boxUnsaved` cleared on every fresh connect: MAIN:1081); `traps.md:328` (a same-user reconnect drops `_sendTokenByTempId` entries except box tempIds: MAIN:1107-1109); `traps.md:410` and `e2e-invariants.md:39` (`_ramWaiting` is RAM only: declared MAIN:253, written box_pump:434); `traps.md:21` (`_boxMediaBodies` holds the ciphertext for a retry: MAIN:583, read box_media_send:108).

## Not verified

- Aliased mutation was found by reading every site where a collection field is read bare (assigned to a local, iterated or passed), not by dataflow analysis. The aliased writes found are listed. One made far from the alias declaration could be missed.
- A write inside a closure (`Timer(() {...})`, `.then`, `finally`) is attributed to the enclosing member.
- Categories are a judgement where a field has two roles; the second role is in the notes column. Rule used for class-built collaborators: replaceable only by a test = f (`_mediaCrypto`, `boxCatchUp`, `boxHiddenNotifier`, `boxOwedRandom`, `profilePhotoScaler`); not replaceable = a (`_api`, `_incomingSound`). `_isDisposed` (public getter with one lib user) and `_currentUserId` (public getter with one lib user) are kept as d and a.
- For category b only the existence of a non-test lib user of the public member was checked (LSP), not what the screen does with the value.
- Whether "delete all local messages" ends waiting rows: `onLocalHistoryWiped` (MAIN:1192-1201) clears none of the pump fields (`_ramWaiting`, `_pumpOwned`, ...); `privacy_safety_screen.dart:1018` calls `encryptionProvider.clearLocalDecryptedContentCache()` first, which is in the encryption layer and was not read. `e2e-invariants.md:39` says waiting rows end at "sign-out / delete-all-local".
- The scenario in "clearAll versus onConnect(false)" where `clearBoxUnsent` runs on a non-reconnect connect is inferred from two call sites; when `ConnectionProvider._currentUserId` is null or differs at that point was not traced.
- The state inside the service objects held by fields (`_boxLists`, `_boxPaused`, `boxCatchUp`, the box links) is outside this slice. Which of their methods mutate was read only for `BoxDevicePause.admit/full` (`services/box/box_device_pause.dart:35-51`) and `BoxCatchUp.mayAnswer/forgetAnswer/markImported/reset` (`services/box/box_catch_up.dart:407-432`); `_boxLists.refresh/invalidate` and `_boxPaused.resume` are counted as writes by name.
- `lsp references` totals include the declaration. The three area docs were searched by field name (`rg -w`) and the matching lines read; they were not read whole.

## Commands used

- `wc -l frontend/lib/providers/messaging_provider.dart frontend/lib/providers/messaging/*.dart` (27 files, 11,808 lines)
- `python .planning/messaging-refactor/tools/fields_scan.py . <out.json> tools/extra_mut.json` (94 fields, 17 top-level), then `tools/gen_fields.py` (reset scopes, matrix) and `tools/gen_md.py` (this file; hand-written parts in `tools/meta.py` and `tools/tail.md`)
- field count check: `sed -n '151,1227p' frontend/lib/providers/messaging_provider.dart | tr -d '\r' | grep -nE '^  [^ /@})]' | grep -E '(;|=)$' | grep -vE '=>| get ' | wc -l` = 92
- site check: for all 1,004 scanned sites (1,001 field sites, 6 of them hand-added alias sites read by eye, plus 3 of `_boxReadEpochKey`), the name is on the cited line (script, 0 failures)
- `rg -n '^(class|enum|typedef|extension|final|const|var|int|bool|String|Map|Set|List|late|abstract|sealed|mixin)\b' frontend/lib/providers/messaging/` and `rg -n '\bstatic\b' frontend/lib/providers/messaging`
- `lsp references --file <f> --line <n> --symbol <name> --timeout 120`, one at a time: 44 public fields/getters/injectors (`tools/lsp/`), 84 public members that touch a field (`tools/lsp2/`)
- doc search: `rg -n -o -w "(<90 field names>)" frontend/docs/e2e-invariants.md docs/contracts/wire.md docs/agents/traps.md frontend/CLAUDE.md`
- `rg -n '_incomingSound\.play|_boxDeliveredOwed|markSendingMessagesFailed|_blobRuns' frontend/lib`
- shadowing check: regex for a local or parameter declared with a field's name in the 27 files (0 hits)
- `grep -c '^  final ' frontend/lib/models/message_model.dart` = 38, and no non-final field line

## Verification pass

Re-checked against the code line after the first draft:

| claim | checked at | result |
|---|---|---|
| 94 fields | parser list against the 92-line grep; `_boxLists` MAIN:338, `receiptsAndTyping` MAIN:614 | holds (92 + 2) |
| every cited site names its field | all 1,004 sites, script | 0 failures; 20 random sites also read by eye |
| `onConnect(false)` resets less than `clearAll`, so a user switch leaks state | `connection_provider.dart:360-364`, `:375`; `lsp references onConnect` | **changed**: app code runs `clearAll` before `onConnect(false)`. Draft called the gap a possible leak; now stated as test-only. |
| `_unwireBox` leaves `boxAlive` and four callbacks | `connection/connection_provider.box.dart:208-216`; LSP: each has one lib writer (`connection_provider.dart:614`, `:699-702`) | holds |
| `_unwireBox` runs after `clearAll` | `connection_provider.box.dart:160`, `:168` | holds for `_releaseAccountState`; the other caller (`_retireOwnQueues`, `:66`) calls no `clearAll`. Wording fixed. |
| in-flight latches released in `finally` | box_send:494-495, box_media_send:146-147, box_pump:309-311, box_receipts:172-173, first_contact_receive:88-90, box_friend_read:261-262, profile:82-83, profile:135-136 | holds |
| `_typingTimers` reset line "1118 via onDisconnect" | MAIN:1118 is the declaration of `onDisconnect` | **changed**: script artifact removed; the reset is MAIN:1123, reached from `dispose` at MAIN:1216 |
| hub site counts in Summary | matrix | **changed**: draft Summary quoted part-file-only site counts; now total sites, same as the hub table |
| `_mediaCrypto` category a | MAIN:156-161: built by the class, only a test setter | **changed** to f (a 21 -> 20, f 5 -> 6) |
| `messages` exposes mutable rows | `models/message_model.dart`: 38 `final` fields, none non-final | gap closed: rows are immutable, the list is live |
| a local shadows a field name | regex over the 27 files | gap closed: 0 hits |
| `_installChat` copies `_messages` | history:105 | holds; "~95" replaced by the line |
| reverse injections | MAIN:914 `ep.onBoxMediaDestroyed`, MAIN:943 `cp.onClientVisible` | holds; lines made exact |
| "reconnect keeps them on purpose (comments)" | MAIN:1089-1092, 1076-1077 | **changed**: comments cover three fields only; said so |
| "`_unwireBox` is the only un-injection" | `chat_input_bar.dart:196` | **changed**: removed; `setComposerFocusRequest(null)` is another |
| doc drift rows | rg over `frontend/lib` (0 hits for the two missing names), box:586, box_store:392, first_contact:219,223 | hold |

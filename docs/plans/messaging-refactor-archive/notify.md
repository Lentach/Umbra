# MessagingProvider: notifications and listeners

Read-only map, HEAD `20abf630`, written 2026-12-15. All paths relative to `C:\Users\olek2\Desktop\fireplace`. Short path prefixes used in tables: `MP` = `frontend/lib/providers/messaging_provider.dart`, `M/x.dart` = `frontend/lib/providers/messaging/messaging_provider.x.dart`, `lib/` = `frontend/lib/`.

## Summary

Key numbers (commands in `## Commands used`):
- `rg -o 'notifyListeners\(\)'` over the 27 library files = **80** text hits = **63 real call sites + 17 comment mentions** (16 file-header/ignore comments + `M/history.dart:24` doc comment; `MP:1009` is a comment too but has no `()` so it is not in the 80).
- Wrappers / overrides / debounce: **none**. No `_notify`, no `@override notifyListeners`, no `scheduleMicrotask`/`Future.microtask`/`addPostFrameCallback` in the library. Every site is a direct synchronous `ChangeNotifier.notifyListeners()`.
- Dispose guards: **5 of 63** sites are guarded (`_isDisposed` x4 incl. one early-return, `_pingEffectConsumerDisposed` x1); 3 timer sites are protected by timer cancellation in `dispose`; the other 55 are unguarded, 20+ of them run in async tails after an `await`.
- Listeners in `frontend/lib`: 2 `context.watch`, 6 `context.select`, 2 `Selector`, 3 direct `addListener` (+1 `removeListener` with no matching `addListener`), 3 indirect `Listenable` hand-offs (`messageGoneWatch`), 0 `Consumer<MessagingProvider>`, 0 `ListenableBuilder`/`AnimatedBuilder`, 0 other providers listening.
- LSP: 322 references to class `MessagingProvider` (113 non-library text hits in `frontend/lib`).

Findings that matter for a split into modules:
1. **One notifier, 63 undifferentiated pings.** Every change (typing in chat B, a receipt for a closed chat, a calm hold, a sibling `alive`) rebuilds `ChatDetailScreen.build` (`lib/screens/chat_detail_screen.dart:375`, `context.watch`) and runs 3 imperative listeners. Only `select`/`Selector` sites are insulated.
2. **`messages` is the live internal list by reference** (`MP:692` `=> _messages`). `_messages` is both reassigned (7 places) and mutated in place (index writes, `add`, `removeWhere`). `ChatDetailScreen._ownRows` returns that same reference to the list view (`chat_detail_screen.dart:154-156`). Any module split that keeps handing out this list keeps the aliasing.
3. **Notify-before-cache-write ordering exists in 4 sites**: `M/history.dart:113`→`:114`, `M/events.dart:37`→`:38`, `M/events.dart:134`→`:136-145`, and `M/box_send.dart:483`→`:488-491`. A listener that reads `cachedMessagesFor()` inside the notification (three do: `chat_detail_screen.dart:161`, `user_card_screen.dart:402`, `shared_media_section.dart:157`) sees the cache one step stale.
4. **Double notifies with no state change between them**: `editMessage` (`MP:1000` via `cancelEditMessage` then `M/actions.dart:120`), `_holdForGate` (`M/send.dart:1005` then `M/box_pump.dart:492`), media sends while replying (`MP:805` then `M/send.dart:141/238/313/379/447`), fresh connect (`MP:1178` then `MP:1114`), delayed retry timer (`M/send.dart:1085` then `:1037`).
5. **`_addMessageToState` always notifies (`M/history.dart:171`), also for a chat that is not open**: nothing in `messages` changed; the visible effect is on `ConversationsProvider` (which notifies itself). Same for receipts whose target row is only in the cache or on disk (`M/box_actions.dart:504`).
6. **Dead listener (current defect)**: `ConversationsScreen` removes `_onMessagingForSilentLine` in `dispose` (`lib/screens/conversations_screen.dart:362`) but never adds it; `messaging.addListener(_onMessagingForSilentLine)` was deleted by commit `7712d1f0` (2026-11-29). `_siblingToUnlink` is read once in `initState` (`:236`). The three `box_alive` notify sites (`M/box_alive.dart:45,56,151`) therefore have no consumer of `siblingToUnlink`; the "Keep" tap (`:582`) cannot hide the line.
7. **`_clearBoxQuotes` notifies synchronously inside `_deleteMessageLocally`** (async function body runs to its first `await`): `M/box_actions.dart:783` fires BEFORE the row is removed and before `M/events.dart:134`.
8. **Two side channels bypass the notifier**: `countdownTickNotifier` (`MP:683`, a public `ValueNotifier<int>` whose only writer is outside the class: `lib/screens/conversations_screen.dart:251`) and the broadcast stream `boxActionFailures` (`MP:606`, 1 subscriber). Plus 3 callback fields into `FriendsProvider` (`MP:532,535,539`).
9. **No test pins notify counts for the message flows.** Only 3 tests count notifications on `MessagingProvider` (wipe = 1, `keepSibling` = 1, sibling heard > 0).
10. No upload progress is published: media send is 3–5 discrete notifies, none carrying progress.

Surprises: the listener in finding 6; `removeExpiredMessages` is driven once per second by `ConversationsScreen` (not the chat screen, contrary to its doc comment `M/actions.dart:186`); `clearPingEffect` uses its own flag `_pingEffectConsumerDisposed` instead of `_isDisposed` (both set together, `MP:1210-1211`).

## 1. `notifyListeners()` sites (63 rows)

Columns: **Guard** = condition under which the call runs. **Dispose** = guard against running after `dispose()`: `none-sync` (synchronous in a public/UI-called method, reachable after dispose only if a caller keeps the provider), `none-async` (runs after at least one `await` in its call chain, no guard), `timer` (inside a `Timer` callback; the timer is cancelled by `dispose`→`onDisconnect`, `MP:1216` / `MP:1118-1125`), or the guard itself. **Coalesce**: nothing coalesces or debounces any site; the column notes adjacent duplicate notifies instead.

| # | Site | Enclosing member | Flow | Guard | Dispose | Coalesce / note |
|---|---|---|---|---|---|---|
| 1 | `MP:716` | `seedCalmHoldForTest` (`@visibleForTesting`) | test seam, calm hold | always | none-sync | - |
| 2 | `MP:724` | `clearCalmHoldForTest` (`@visibleForTesting`) | test seam, calm hold | always | none-sync | - |
| 3 | `MP:805` | `_clearReplyingToAfterSendStart` | media send start (callers `M/send.dart:140,237,312,378,446`) | `_replyingToMessage != null` | none-sync | always followed at once by the caller's own notify (rows 48-52) |
| 4 | `MP:905` | `setIsRecordingVoice` | local voice recording flag | always (no equality check) | none-sync | callers `lib/widgets/input/recording_controller.dart:293,515,572,688` |
| 5 | `MP:977` | `setReplyingTo` | reply target set/cleared | always (also for `null`→`null`) | none-sync | - |
| 6 | `MP:983` | `clearReplyingTo` | reply target cleared | `_replyingToMessage != null` | none-sync | - |
| 7 | `MP:993` | `beginEditMessage` | enter edit mode | always | none-sync | - |
| 8 | `MP:1000` | `cancelEditMessage` | leave edit mode | `_editingMessage != null` | none-sync | when called from `editMessage` (`M/actions.dart:86,97,101,119`), row 15 follows at once |
| 9 | `MP:1012` | `clearPingEffect` | ping overlay finished | `!_pingEffectConsumerDisposed` (`MP:1010`) | `_pingEffectConsumerDisposed` (set in `dispose`, `MP:1211`) | caller is a widget microtask: `lib/widgets/ping_effect_overlay.dart:50,65` |
| 10 | `MP:1114` | `onConnect` | socket connect / reconnect | always | none-sync | on a fresh connect preceded by row 11 (`connection_provider.dart:364` then `:375`) |
| 11 | `MP:1178` | `clearAll` | logout / account switch / fresh device life | always | none-sync | - |
| 12 | `MP:1185` | `clearMessages` | chat screen closed | always | none-sync; the only caller checks `isDisposed` (`lib/screens/chat_detail_screen.dart:140-142`) | - |
| 13 | `MP:1199` | `onLocalHistoryWiped` | "delete all local messages" | always | none-sync | `ConversationsProvider.onLocalHistoryWiped` runs first (`MP:1198`) |
| 14 | `M/actions.dart:56` | `deleteMessage` | delete of a failed unsent row | failed own row with `tempId` that was kept/waiting (`:44-48`) | none-sync | - |
| 15 | `M/actions.dart:120` | `editMessage` | optimistic edit applied | passes all eligibility checks (`:79-103`) | none-sync | 2nd of a pair with row 8 |
| 16 | `M/actions.dart:153` | `_revertPendingEdit` | edit failed, revert | `_pendingEdits` held the id (`:130`) | none-async (caller `M/box_actions.dart:889` after `await _sendBoxAction`) | - |
| 17 | `M/actions.dart:203` | `removeExpiredMessages` | expiry tick | something expired in `_messages` or cache (`:200`) | none-sync | driven every 1 s by `lib/screens/conversations_screen.dart:246-252` |
| 18 | `M/box.dart:450` | `_holdForeign` | inbound: calm hold of a foreign-identity frame | calm-hold branch (`:430-431`) | none-async | fires on EVERY offer of the frame, not only the first |
| 19 | `M/box.dart:481` | `confirmCalmHold` | calm hold tapped → `checking` | hold exists and not already checking | none-sync | - |
| 20 | `M/box.dart:491` | `confirmCalmHold` | no longer eligible → red hold | `!await enc.calmHoldEligible` and same hold object | none-async | - |
| 21 | `M/box.dart:519` | `confirmCalmHold` | confirm result (confirmed/refused/transient) | same hold object (`:500`) | none-async | - |
| 22 | `M/box.dart:620` | `_clearCalmHold` | friendship ended / held frame dropped | a calm hold was removed | none-sync or none-async by caller (`M/box.dart:73,606,631`, `M/first_contact_end.dart:86`) | from `_afterBoxFriendshipEnded` followed at once by row 45 |
| 23 | `M/box_actions.dart:504` | `_showBoxRow` | any change to a held box row: receipt, read mark, reaction, edit settle (callers `M/box_actions.dart:514,828,848`; `_replaceBoxRow` callers `:610,618,846,901`, `M/box_receipts.dart:287,489`) | always, even when the row is not in `_messages` (`:497-498`) | none-async (all callers except `:828` come after an `await`); `_replaceBoxRow` skips deleted ids (`:513`) | one notify PER wire id in a receipt loop |
| 24 | `M/box_actions.dart:783` | `_clearBoxQuotes` | delete: quote words of loaded replies cleared | `shown.isNotEmpty` | none-sync when started from `_deleteMessageLocally` (`M/events.dart:104`, before the first `await`), none-async from `_applyBoxDelete` (`M/box_actions.dart:732`) | - |
| 25 | `M/box_alive.dart:45` | `keepSibling` | "Keep" a silent sibling | `!_isDisposed` | `_isDisposed` | no live listener reads `siblingToUnlink` (finding 6) |
| 26 | `M/box_alive.dart:56` | `_heardFromSibling` (`.then` callback) | sibling frame read | `moved && asked && !_isDisposed` | `_isDisposed` | same |
| 27 | `M/box_alive.dart:151` | `_siblingAlivePass` (`finally`) | per-connect sibling pass | `!_isDisposed && siblingToUnlink != before` | `_isDisposed` | same |
| 28 | `M/box_friend_read.dart:350` | `_takeFriendHandoff` | friend's queue handoff stored | `FriendWrite.stored` | none-async | - |
| 29 | `M/box_friend_read.dart:574` | `onBoxReady` | box session ready (wired `connection_provider.dart:588`) | always | none-sync (callback from `BoxSession`) | - |
| 30 | `M/box_local_rows.dart:86` | `_mergeLocalBoxRows` | chat open / reread: stored rows merged | `missing.isNotEmpty`, chat still viewed (`:30-31`) | `_isDisposed` early return (`:29`; no `await` between `:29` and `:86`) | - |
| 31 | `M/box_media_send.dart:249` | `_uploadBoxMediaAndSend` | media upload done: row gets `box:` url and keys | row still in `_messages` (`index != -1`) | none-async | - |
| 32 | `M/box_pump.dart:386` | `_dropWaiter` | pump drops a waiting row | a temp row was removed | none-async | - |
| 33 | `M/box_pump.dart:492` | `_setRow` | waiting/sending status of a row (callers `:359` `_claimWaiter`, `:475` `_setRowWaiting` ← `:307,341,415,498,541,553`) | row found by `tempId` | none-sync or none-async by caller | from `_holdForGate` (`:415`) it directly follows row 60 |
| 34 | `M/box_receipts.dart:506` | `_showBoxTyping` (Timer) | peer text-typing indicator expires | timer fires | timer (`_typingTimers`, cancelled `MP:1120-1123`) | - |
| 35 | `M/box_receipts.dart:516` | `_showBoxTyping` (Timer) | peer voice indicator expires | timer fires | timer (`_boxVoiceTimers`, cancelled by `_cancelBoxVoiceTimers`, `MP:1124`) | - |
| 36 | `M/box_receipts.dart:522` | `_showBoxTyping` | peer `typ` frame (text or voice, on or off) | always (also when the value did not change) | none-async (inside a box read) | - |
| 37 | `M/box_store.dart:191` | `_startBoxCountdowns` | disappearing countdown starts on shown rows | `started` (client visible, chat viewed, a row with ttl and no deadline) | none-sync or none-async by caller (`M/actions.dart:28`, `M/box_local_rows.dart:94`, `M/box_store.dart:382`) | - |
| 38 | `M/events.dart:37` | `_clearChatLocally` | clear chat on this device | always | none-sync | cache entry removed AFTER the notify (`:38`) |
| 39 | `M/events.dart:54` | `onConversationsRemovedForUser` | unfriend / block | `targets` non-empty | none-sync | - |
| 40 | `M/events.dart:134` | `_deleteMessageLocally` | delete-for-me; delete-for-everyone applied | always | none-sync or none-async by caller (`M/actions.dart:68`, `M/box_actions.dart:730`) | cache updated AFTER the notify (`:136-145`) |
| 41 | `M/first_contact_accept.dart:265` | `_afterBoxFriendship` | friendship over the box began | always | none-async (callers `M/first_contact_accept.dart:103,289`, `M/first_contact_receive.dart:157,236`) | 3 callbacks to other providers fire first (`:260-262`) |
| 42 | `M/first_contact_end.dart:88` | `_afterBoxFriendshipEnded` | friendship over the box ended | always | none-async | may directly follow row 22 |
| 43 | `M/history.dart:32` | `loadCachedMessages` | chat open, warm cache | cache non-empty | none-sync | - |
| 44 | `M/history.dart:113` | `_installChat` (via `getMessages` `:71`, `seedMessagesForTest` `:121`) | chat open | always | none-sync | `_updateCache` AFTER the notify (`:114`) |
| 45 | `M/history.dart:171` | `_addMessageToState` | a message is shown: own send settled (`M/box_send.dart:483`), inbound (`M/box_store.dart:374`) | always, also when the chat is not open | none-async | - |
| 46 | `M/profile.dart:320` | `_takeOwnProfile` | sibling's `profile` frame taken | `photos.takeSibling` true | none-async | - |
| 47 | `M/profile.dart:330` | `_afterProfileChange` | friend's photo changed | always (caller `:303`) | none-async | - |
| 48 | `M/send.dart:69` | `sendMessage` | text send, optimistic row | active chat + user + conversation exist | none-sync | - |
| 49 | `M/send.dart:105` | `sendPing` | ping send, optimistic row | active chat + user | none-sync | - |
| 50 | `M/send.dart:141` | `sendImageMessage` | image send, optimistic row | active chat + user | none-sync | preceded by row 3 when replying |
| 51 | `M/send.dart:187` | `_applyMediaPreview` | image/GIF geometry known (callers `:158,400`) | row found by `tempId` | none-async | - |
| 52 | `M/send.dart:238` | `sendVoiceMessage` | voice send, optimistic row | user + conversation id | none-sync | preceded by row 3 when replying |
| 53 | `M/send.dart:313` | `sendVideoMessage` | video send, optimistic row | active chat + user | none-sync | preceded by row 3 when replying |
| 54 | `M/send.dart:379` | `sendGif` | GIF send, optimistic row | active chat + user | none-sync | preceded by row 3 when replying |
| 55 | `M/send.dart:447` | `sendFileMessage` | file send, optimistic row | active chat + user | none-sync | preceded by row 3 when replying |
| 56 | `M/send.dart:607` | `_retryNow` | retry: held attachment re-upload | failed non-text row with held body | none-sync (first step of the retry) or none-async from the pump (`M/box_pump.dart:334`) | - |
| 57 | `M/send.dart:627` | `_retryNow` | retry: ping | failed ping row | same | - |
| 58 | `M/send.dart:648` | `_retryNow` | retry: attachment already on the box | failed row with `box:` url + keys | same | - |
| 59 | `M/send.dart:675` | `_retryNow` | retry: voice from local file | failed voice row with local path | same | - |
| 60 | `M/send.dart:710` | `_retryNow` | retry: text | failed non-empty text row | same | - |
| 61 | `M/send.dart:1005` | `_markMessageFailed` (25 call sites, `rg` in `## Commands used`) | any send failure | always, also when the row is no longer in `_messages` (`:1000-1004`) | none-async (all but a few callers) | - |
| 62 | `M/send.dart:1037` | `_scheduleDelayedRetry` (Timer, 4 s) | auto-retry after a timeout error | timer fires; always, even when `_retrySendInPlace` did nothing | timer (`_delayedRetryTimer`, cancelled by `_cancelDelayedRetryIfAny`, `MP:1117`) | directly follows row 63 when the retry starts |
| 63 | `M/send.dart:1085` | `_retrySendInPlace` | auto-retry flips row to `sending` | failed, not waiting, text or ping, conversation known | timer (via row 62) or none-sync (`retrySendInPlaceForTest` `:1042`) | - |

Row count check: 63 rows = `rg -n 'notifyListeners\(\)' <27 files> | rg -v ':\s*//' | wc -l` = 63.

### 1a. The 17 comment hits that complete the 80

| # | Site | Kind |
|---|---|---|
| c1 | `M/actions.dart:4` | header comment |
| c2 | `M/box_actions.dart:3` | header comment |
| c3 | `M/box_alive.dart:3` | header comment |
| c4 | `M/box_friend_read.dart:3` | header comment |
| c5 | `M/box_local_rows.dart:3` | header comment |
| c6 | `M/box_media_send.dart:3` | header comment |
| c7 | `M/box_pump.dart:3` | header comment |
| c8 | `M/box_receipts.dart:3` | header comment |
| c9 | `M/box_store.dart:3` | header comment |
| c10 | `M/decrypt.dart:4` | header comment (file has no call site) |
| c11 | `M/events.dart:4` | header comment |
| c12 | `M/first_contact_accept.dart:3` | header comment |
| c13 | `M/first_contact_end.dart:3` | header comment |
| c14 | `M/history.dart:4` | header comment |
| c15 | `M/history.dart:24` | doc comment of `loadCachedMessages` |
| c16 | `M/profile.dart:3` | header comment |
| c17 | `M/send.dart:4` | header comment |

Part files with NO call site (10): `box_relay`, `box_resend`, `box_send`, `box_sibling_read`, `box_sync`, `decrypt`, `first_contact`, `first_contact_friend`, `first_contact_receive`, `first_contact_relay` (`decrypt` still carries the header comment). They notify only through members listed above (`_addMessageToState`, `_markMessageFailed`, `_afterBoxFriendship`, `_mergeLocalBoxRows`, `_heardFromSibling`, `_takeOwnProfile`).

## 2. Indirection

| Kind | Result | Evidence |
|---|---|---|
| Override of `notifyListeners` | none | `rg -n 'void notifyListeners' <27 files>` = 0 hits |
| Wrapper (`_notify…`) | none | `rg -n '_notify\w*\(' <27 files>` = 0 hits |
| Microtask / post-frame / debounced notify | none | `rg -n 'scheduleMicrotask|addPostFrameCallback|Future\.microtask' <27 files>` = 0 hits |
| Timer-driven notify | 3 sites | `M/box_receipts.dart:506` (text typing expiry), `:516` (voice expiry), `M/send.dart:1037` (4 s delayed retry) |
| De-facto fan-in helpers (members whose only UI effect is the notify at their end) | `_markMessageFailed` 25 callers → `M/send.dart:1005`; `_replaceBoxRow` 6 callers + `_showBoxRow` 3 callers → `M/box_actions.dart:504`; `_setRowWaiting` 6 callers + `_setRow` 2 callers → `M/box_pump.dart:492`; `_addMessageToState` 2 callers → `M/history.dart:171`; `_clearReplyingToAfterSendStart` 5 callers → `MP:805`; `_startBoxCountdowns` 3 callers → `M/box_store.dart:191`; `_afterBoxFriendship` 4 callers → `M/first_contact_accept.dart:265`; `_clearCalmHold` 4 callers → `M/box.dart:620` | caller lists from the `rg` loop in `## Commands used` |
| Dispose flags | `_isDisposed` (`MP:1206`, set `MP:1210`, public `isDisposed` `MP:1205`); `_pingEffectConsumerDisposed` (`MP:660`, set `MP:1211`) | read sites of `_isDisposed` near notifies: `M/box_alive.dart:45,56,151`, `M/box_local_rows.dart:29` |
| Other notification channels owned by the class | `countdownTickNotifier` `ValueNotifier<int>` (`MP:683`, disposed `MP:1223`); `boxActionFailures` broadcast `Stream<BoxActionFailure>` (`MP:587-588`, getter `MP:606`, writer `M/box_actions.dart:450`, closed `MP:1224`); callbacks `onBoxContactsChanged` (`MP:532`), `onBoxFriendshipMade` (`MP:535`), `onBoxFriendshipEnded` (`MP:539`); `boxHiddenNotifier.notifyIfHidden()` (native card, `M/box.dart:576`, `M/box_store.dart:334`) | - |

Framework note [INFERENCE, Flutter semantics, not repo code]: `ChangeNotifier.notifyListeners()` calls every listener synchronously each time. `provider`'s element only marks dependents dirty, so N notifies inside one frame cost one rebuild of each `watch`/`select` widget, but the 3 `addListener` callbacks and every `select`/`Selector` selector run N times.

## 3. Listeners

Source column: `LSP` = row is in `lsp references` of the class or the member (files under `.planning/messaging-refactor/tools/`); `TEXT` = found by `rg` only (the provider is passed as a plain `Listenable`, so no class reference exists at the subscription).

### 3a. Subscribed to `MessagingProvider.notifyListeners`

| # | Listener | Mechanism | Location | Members read in build / listener | Source |
|---|---|---|---|---|---|
| L1 | `_ChatDetailScreenState.build` | `context.watch<MessagingProvider>()` (whole provider) | `lib/screens/chat_detail_screen.dart:375` | `messages` (`:154` via `_ownRows`), `cachedMessagesFor()` (`:161`), `showPingEffect` (`:360`), `isRecordingVoice` / `isPartnerRecordingVoice()` / `isPartnerTyping()` (`lib/screens/chat_detail/header.dart:111,112,115`, called `chat_detail_screen.dart:508`), `messageById()` (`lib/screens/chat_detail/scroll.dart:114`, called `chat_detail_screen.dart:517`), `boxFriendPending()` (`:544`) | LSP |
| L2 | `_ChatDetailScreenState.build` | `context.select<MessagingProvider, CalmHoldState?>` (conditional: only when `otherUser != null && !peerIdentityChanged`) | `lib/screens/chat_detail_screen.dart:454-456` | `calmHoldState(otherUser.id)` | LSP |
| L3 | user card shared-media `Builder` | `context.watch<MessagingProvider>()` | `lib/screens/user_card_screen.dart:400-402` | `cachedMessagesFor(conversationId)` | LSP |
| L4 | conversation list row | `Selector<MessagingProvider, bool>` (one per visible row) | `lib/screens/conversations_screen.dart:1018-1019` | `isPartnerTyping(conv.id)` | LSP |
| L5 | conversation list row (inside L4's builder) | `context.select<MessagingProvider, bool>` | `lib/screens/conversations_screen.dart:1036-1038` | `calmHoldState(otherUser.id) != null` | LSP |
| L6 | Privacy & Safety screen | `context.select<MessagingProvider, bool>` | `lib/screens/privacy_safety_screen.dart:244-246` | public field `boxFriends?.onBox` (relies on `onBoxReady` notify, `M/box_friend_read.dart:574`) | LSP |
| L7 | `ChatInputBar.build` | `context.select<MessagingProvider, MessageModel?>` | `lib/widgets/input/chat_input_bar.dart:267-269` | `replyingToMessage` | LSP |
| L8 | `ChatInputBar.build` | `context.select<MessagingProvider, MessageModel?>` | `lib/widgets/input/chat_input_bar.dart:270-272` | `editingMessage` | LSP |
| L9 | `ChatInputBar` reply bar | `Selector<MessagingProvider, MessageModel>` (only while replying) | `lib/widgets/input/chat_input_bar.dart:365-369` | `messages` (scanned by `findMessageById`) | LSP |
| L10 | `ChatInputBar` state | `addListener(_onMessagingProviderChanged)` in `didChangeDependencies`; removed `:169,197` | `lib/widgets/input/chat_input_bar.dart:171`; callback `lib/widgets/input/chat_input_bar/send.dart:314-317` | `replyingToMessage`, `editingMessage` (also read once at `chat_input_bar.dart:173-174`) | LSP + TEXT |
| L11 | `FailedSendRetry._buildWaiting` | `context.select<MessagingProvider, SendWaitReason>` (per waiting row) | `lib/widgets/message/failed_send_retry.dart:65-67` | `sendWaitReason(message)` | LSP |
| L12 | media gallery state | `addListener(_onMessagesChanged)`; removed `:111` | `lib/widgets/message/media_gallery.dart:106`; callback `:121-135` | `messages` (`:116`) | LSP (field) + TEXT (subscription) |
| L13 | fullscreen video state | `addListener(_onMessagesChanged)` only if the clip is in the chat; removed `:165` | `lib/widgets/message/video_fullscreen_view.dart:132`; callback `:148-161` | `messages` (`:138`) | LSP (field) + TEXT (subscription) |
| L14 | message context menu | provider passed as `Listenable` to `messageGoneWatch`; `watch.changes.addListener(onChange)` | hand-off `lib/widgets/message/chat_message_bubble.dart:96`; subscription `lib/widgets/message/message_context_menu_overlay.dart:632-633` | `messages` (closure `() => messaging.messages`) | TEXT |
| L15 | voice message context menu | same as L14 | hand-off `lib/widgets/message/voice_message_content.dart:93` | `messages` | TEXT |
| L16 | user card fullscreen photo | provider passed as `Listenable`; `goneWatch.changes.addListener(onChange)`, removed `:58` | hand-off `lib/widgets/user_card/shared_media_section.dart:155-159`; subscription `:40` | `cachedMessagesFor(conversationId)` | TEXT |
| L17 | `ConversationsScreen` sibling line | **not subscribed**: `removeListener(_onMessagingForSilentLine)` only | `lib/screens/conversations_screen.dart:362` (remove), `:224-229` (callback), `:236` (one-shot read) | `siblingToUnlink` | LSP + TEXT; `git log -S'addListener(_onMessagingForSilentLine'` → removed in `7712d1f0` |

Not present anywhere in `frontend/lib` (text search): `Consumer<MessagingProvider>`, `Provider.of<MessagingProvider>`, `ListenableBuilder`/`AnimatedBuilder` on the provider, `ProxyProvider`. No provider or service calls `addListener` on `MessagingProvider`.

### 3b. Side channels

| Channel | Listener | Location | Reads |
|---|---|---|---|
| `countdownTickNotifier` | `ValueListenableBuilder<int>` in conversation tile | `lib/widgets/conversation_tile.dart:178` | tick only |
| `countdownTickNotifier` | `ValueListenableBuilder<int>` in message metadata row | `lib/widgets/message/message_metadata_row.dart:135-136` | tick only |
| `countdownTickNotifier` | `ValueListenableBuilder<int>` in voice bubble | `lib/widgets/message/voice_message_content.dart:401-404` | tick only |
| `countdownTickNotifier` | writer (outside the class) | `lib/screens/conversations_screen.dart:251` (1 s `Timer.periodic`, `:246`) | skips while `isRecordingVoice` (`:248`) |
| `boxActionFailures` | `StreamSubscription` in chat screen | `lib/screens/chat_detail_screen.dart:208`, cancelled `:297` | failure enum |
| `onBoxContactsChanged` / `onBoxFriendshipMade` / `onBoxFriendshipEnded` | `FriendsProvider` methods | wired `lib/providers/connection_provider.dart:699-702` (`lookupHandle` `:699`) | - |

### 3c. Non-listening readers (`context.read` / held reference; they see state only when they run)

`messages`: `lib/widgets/message/chat_message_bubble.dart:70`, `lib/widgets/message/voice_message_content.dart:132` (both inside build helpers, relying on the parent's rebuild), `lib/screens/chat_detail/scroll.dart:208`. `editingMessage`: `lib/widgets/input/chat_input_bar/send.dart:374,421,431`. `currentUserId`: `lib/widgets/audio/playback_controller.dart:172`. `isRecordingVoice`: `lib/screens/conversations_screen.dart:248`. `isDisposed`: `lib/screens/chat_detail_screen.dart:140`. `sendRefusedForIdentity()`: `lib/widgets/message/failed_send_retry.dart:59`. `countdownTickNotifier` is fetched with `context.read` at all three builder sites.

## 4. Per-flow notification counts (all numbers DERIVED from the code path, not measured)

Notation: `N@site`. Order is execution order. "ConversationsProvider" notifies are not counted.

| Flow | Entry | Sequence (state write → notify) | Count (DERIVED) |
|---|---|---|---|
| Send text, success | `sendMessage` `M/send.dart:22` | `_messages.add(temp)`, `_replyingToMessage = null` → N@`M/send.dart:69`. Async `_encryptAndSend` (`:745`) → `_sendOverBox` (`M/box_send.dart:286`) → record persisted → `_addMessageToState` (`M/box_send.dart:483`): temp row removed, sent row added, last message updated → N@`M/history.dart:171`; cache updated after (`M/box_send.dart:488-491`) | **2** DERIVED |
| Send text, fails (E2E not ready, no route, no session, too long, no local id, no peer device took it, exception) | same | N@`:69` → `_markMessageFailed` → N@`M/send.dart:1005` | **2** DERIVED |
| Send text, joins the waiting line (queue busy, calm hold) | same | N@`:69` → `_holdForGate` (`M/box_pump.dart:407`): N@`M/send.dart:1005` then N@`M/box_pump.dart:492` back to back; later the pump adds ≥1 (`_claimWaiter` → `:492`) plus the outcome | **3** DERIVED, then pump (not fully traced) |
| Send text, timeout exception | same | N@`:69`, N@`:1005`, 4 s later N@`M/send.dart:1085` then N@`:1037`, then the retry's outcome (N@`M/history.dart:171` or N@`:1005`) | **5** DERIVED |
| Send text, duplicate latch / signed out mid-flight | same | N@`:69` only (duplicate latch `M/send.dart:786-792`; signed-out return in `_sendOverBox`, the `_currentUserId != ownUserId` checks in `M/box_send.dart`, lines not re-read) | **1** DERIVED |
| Receive text, chat open, app visible, no timer | `consumeBoxEntry` `M/box.dart:20` → `_consumeBoxMessage` `M/box_store.dart:242` → `_storeBoxMessage` `:308` → `_showBoxMessage` `:361` → `_addMessageToState` `M/history.dart:128` | row added, last message updated, `markConversationRead` (`M/actions.dart:26`) starts the read receipt (async), typing flags cleared → N@`M/history.dart:171`. Then async: `_reportBoxRead`/`_markBoxRead` → `_replaceBoxRow` → N@`M/box_actions.dart:504` once per unread peer wire id (1 for this message) | **2** DERIVED (1 if receipts are on and no peer device took the `rcpt r`: `M/box_receipts.dart:240-245`) |
| Receive text, chat open, disappearing timer | same | `_startBoxCountdowns` inside `markConversationRead` sets `expiresAt` → N@`M/box_store.dart:191` BEFORE N@`M/history.dart:171`; then N@`M/box_actions.dart:504` (read mark). If the active id is null but `_openConversationId` matches, `markConversationRead` is skipped (`M/history.dart:157`) and N@`:191` comes AFTER `:171` from `M/box_store.dart:382` | **3** DERIVED |
| Receive text, chat open, client not visible | same | `markConversationRead` returns (`M/actions.dart:27`) → N@`M/history.dart:171` | **1** DERIVED |
| Receive text, chat closed | same | no write to `_messages`; `ConversationsProvider.updateLastMessage` + `incrementUnreadCount`; typing flags cleared → N@`M/history.dart:171` | **1** DERIVED |
| Receive: duplicate / tombstoned / empty | `_consumeBoxMessage` `M/box_store.dart:242-281` | returns before `_storeBoxMessage` | **0** DERIVED |
| Parked actions applied on store | `_applyParkedBoxActions` `M/box_actions.dart:674` | +N@`:504` per applied react/edit | **+0..n** DERIVED |
| Delivery receipt (inbound `rcpt d`) | `_takeBoxSignal` `M/box_receipts.dart:432` → `_takeBoxReceipt` `:470` | per wire id whose status advances: `_showBoxRow` writes `_messages[i]`, cache, `_boxUnsaved`, last message → N@`M/box_actions.dart:504`, then record persisted | **1 per advanced wire id** (0..`E2eEnvelope.maxReceiptWireIds` per frame) DERIVED |
| Read receipt (inbound `rcpt r`) | same | same path with `read`; dropped when the switch is off (`M/box_receipts.dart:461-464`) | **1 per advanced wire id**, **0** with switch off DERIVED |
| Typing start (inbound, text) | `_takeBoxSignal` → `_showBoxTyping` `M/box_receipts.dart:497` | `_typingStatus[c] = true`, timer armed → N@`:522`; every repeated `on` frame again N@`:522` | **1 per frame** DERIVED |
| Typing stop (inbound, text) | timer `M/box_receipts.dart:503-507`, or an `on:false` frame, or the peer's message | timer: N@`:506`; frame: N@`:522`; message: cleared inside `_addMessageToState` (`M/history.dart:163-167`), no extra notify | **1 / 1 / 0** DERIVED |
| Voice-recording indicator (inbound) | `_showBoxTyping` voice branch | on: N@`:522`; off: N@`:522`; expiry: N@`:516` | **1** each DERIVED |
| Typing (outbound) | `emitTyping` `M/send.dart:~545` → `_sendBoxTyping` `M/box_receipts.dart:304` | no notify | **0** DERIVED |
| Local recording flag | `setIsRecordingVoice` `MP:903` | N@`MP:905` per call | **1** per call DERIVED |
| Edit own message, success | `beginEditMessage` `MP:989`, then `editMessage` `M/actions.dart:74` | N@`MP:993`. Then: row replaced, quotes re-enriched, last message + cache updated → `cancelEditMessage` N@`MP:1000` → N@`M/actions.dart:120`. Async `_editOverBox` (`M/box_actions.dart:860`): `_replaceBoxRow` → N@`M/box_actions.dart:504` | **1 + 3** DERIVED |
| Edit own message, send failed | same | N@`MP:993`; N@`MP:1000`, N@`M/actions.dart:120`; `_revertPendingEdit` → N@`M/actions.dart:153`; `BoxActionFailure.edit` on the stream | **1 + 3** DERIVED |
| Edit refused locally (not found, not eligible, unchanged) | `editMessage` `M/actions.dart:83-103` | `cancelEditMessage` → N@`MP:1000` | **1** (0 if not in edit mode) DERIVED |
| Edit inbound | `_takeBoxAction` `M/box_actions.dart:524` → `_applyBoxAction` `:588` | `_replaceBoxRow` → N@`:504`; dropped or parked → none | **1 / 0** DERIVED |
| Delete for me | `deleteMessage(forEveryone: false)` `M/actions.dart:38` → `_deleteMessageLocally` `M/events.dart:96` | [replies quoting it are loaded: quote words cleared → N@`M/box_actions.dart:783`] → row removed, last message updated → N@`M/events.dart:134` → cache updated | **1** (2 with loaded replies) DERIVED |
| Delete a failed unsent row | `deleteMessage` `M/actions.dart:44-57` | row removed, cache updated → N@`M/actions.dart:56` | **1** DERIVED |
| Delete for everyone (own) | `_deleteOverBox` `M/box_actions.dart:910` | not sent: no notify, `BoxActionFailure.delete` on the stream. Sent: `_applyBoxDelete` (`:723`) → `_deleteMessageLocally` as above → second `_clearBoxQuotes` finds nothing left | **0** / **1** (2 with loaded replies) DERIVED |
| Delete inbound | `_takeBoxAction` → `_applyBoxDelete` | target held: as above; not held: only N@`:783` if a loaded reply quotes it | **0..2** DERIVED |
| Clear chat | `clearChatHistory` `M/actions.dart:35` → `_clearChatLocally` `M/events.dart:13` | rows removed, reply/edit target dropped → N@`M/events.dart:37` → cache entry removed | **1** DERIVED |
| Reaction own | `addReaction`/`removeReaction` `M/actions.dart:~170-183` → `_reactOverBox` `M/box_actions.dart:814` | no change: none. Else optimistic `_showBoxRow` → N@`:504`; after the send: `_replaceBoxRow` (sent) or `_showBoxRow` (revert) → N@`:504` | **0 / 2** (1 if the row vanished meanwhile) DERIVED |
| Reaction inbound | `_applyBoxAction` | N@`:504` if the reactor's emoji changes | **1 / 0** DERIVED |
| Media send: image or GIF, success | `sendImageMessage` `M/send.dart:121`, `sendGif` `:359` | [replying: N@`MP:805`] → optimistic row → N@`M/send.dart:141` (`:379` GIF) → [preview extracted: N@`:187`] → upload → row gets `box:` url + keys → N@`M/box_media_send.dart:249` → `_encryptAndSend` → N@`M/history.dart:171` | **3**, +1 preview, +1 replying (max **5**) DERIVED |
| Media send: video, file, voice, success | `M/send.dart:282`, `:423`, `:190` | [N@`MP:805`] → N@`:313`/`:447`/`:238` → N@`M/box_media_send.dart:249` → N@`M/history.dart:171` | **3** (+1 replying) DERIVED |
| Media send: failure before/at upload | same | optimistic notify(ies) → N@`M/send.dart:1005`; waiting line: + N@`M/box_pump.dart:492` | **2..4** DERIVED |
| Media send: progress | - | no progress value exists; `rg -in progress` in the library = 1 comment hit (`MP:686`) | **0** progress notifies DERIVED |
| Reconnect, same user | `ConnectionProvider.connect` `lib/providers/connection_provider.dart:354,375` → `onConnect(true)` `MP:1043` | typing/voice maps, reply/edit target, pending edits, send latches cleared (`MP:1086-1110`) → N@`MP:1114`. Conditional follow-ups: `onBoxReady` N@`M/box_friend_read.dart:574`; `onE2EReady` (`connection_provider.dart:634-641`) → `rereadOpenChat` → N@`M/box_local_rows.dart:86` if records hold rows the chat lacks; `_siblingAlivePass` N@`M/box_alive.dart:151` if the line changed | **1** + up to 3 conditional DERIVED |
| Connect, new user / first connect | `connection_provider.dart:360-365,375` | `clearAll` → N@`MP:1178`; `onConnect(false)` → N@`MP:1114` | **2** DERIVED |
| `clearAll` / logout | `ConnectionProvider.disconnect(isLogout: true)` `lib/providers/connection/connection_provider.lifecycle.dart:161-172` → `_releaseAccountState` `lib/providers/connection/connection_provider.box.dart:157-160` → `clearAll` `MP:1128` | all state cleared (`MP:1129-1177`) → N@`MP:1178` (last statement) | **1** DERIVED |
| Chat opens, cold cache | `ChatDetailScreen.initState` post-frame `lib/screens/chat_detail_screen.dart:222-226` → `loadCachedMessages` (false) → `getMessages` `M/history.dart:70` | `_installChat`: `_openConversationId`, reply/edit target, `_messages` (filtered, sorted) → N@`M/history.dart:113` → cache. `markConversationRead`. Async `_mergeLocalBoxRows`: `_messages` replaced with merged rows, cache, re-enrich → N@`M/box_local_rows.dart:86`; then read marks N@`M/box_actions.dart:504` per unread peer row, countdowns N@`M/box_store.dart:191` if any start | **2** + n unread + ≤1 DERIVED (1 if the chat has no stored rows) |
| Chat opens, warm cache | same | N@`M/history.dart:32` → N@`:113` → [records hold more: N@`M/box_local_rows.dart:86`] → read marks / countdowns as above | **2** (3) + n unread + ≤2 DERIVED |
| Chat switch on desktop / resume | `didUpdateWidget` `lib/screens/chat_detail_screen.dart:252-254`; `reassertOpenConversationOnResume` `lib/utils/chat_resume_reassert.dart:21-23` | same two calls as above | same DERIVED |
| Chat closes | `_clearActiveConversationIfThisChat` `lib/screens/chat_detail_screen.dart:129-144` | `_messages = []`, `_openConversationId = -1` → N@`MP:1185` | **1** (0 if another chat became active) DERIVED |

## 5. What the UI reads: public members ranked by subscribed readers

"Subscribed readers" = rows of table 3a that read the member inside a build or listener. Counts are from table 3a (LSP for the member unless marked).

| Rank | Member | Subscribed readers | Returns | Location |
|---|---|---|---|---|
| 1 | `messages` | 6 (L1, L9, L12, L13, L14, L15) + 3 non-listening | **the internal list by reference**: `List<MessageModel> get messages => _messages;` Mutated in place (e.g. `M/send.dart:65`, `M/history.dart:134,145,147`, `M/box_actions.dart:498`, `M/actions.dart:109,201`) and reassigned (`MP:1046,1129,1183,1193`, `M/history.dart:31,105`, `M/box_local_rows.dart:81`) | `MP:692` |
| 2 | `cachedMessagesFor(id)` | 3 (L1, L3, L16 TEXT) | a new `List.unmodifiable` copy per call (elements shared) | `M/history.dart:21-22` |
| 3 | `calmHoldState(peerId)` | 2 (L2, L5) | enum value read from the mutable `CalmHold` object (`state` is mutated in place, `M/box.dart:480,517`) | `M/box.dart:469` |
| 3 | `isPartnerTyping(id)` | 2 (L1, L4) | `bool` copy from `_typingStatus` | `MP:896-897` |
| 3 | `replyingToMessage` | 2 (L7, L10) | the stored `MessageModel` reference | `MP:694` |
| 3 | `editingMessage` | 2 (L8, L10) + 3 non-listening | the stored `MessageModel` reference | `MP:695` |
| 7 | `isPartnerRecordingVoice(id)` | 1 (L1) | `bool` copy | `MP:899-900` |
| 7 | `isRecordingVoice` | 1 (L1) + 1 timer read | public mutable FIELD (no getter); written only through `setIsRecordingVoice` in `frontend/lib` (LSP: readers `header.dart:111`, `conversations_screen.dart:248`) | `MP:687` |
| 7 | `showPingEffect` | 1 (L1) | `bool` | `MP:696` |
| 7 | `messageById(id)` | 1 (L1) | element reference from `_messages` | `MP:743-748` |
| 7 | `boxFriendPending(peer)` | 1 (L1) | computed `bool` | `M/box_friend_read.dart:552` |
| 7 | `sendWaitReason(row)` | 1 (L11) | computed enum | `M/box_pump.dart:51` |
| 7 | `boxFriends` (`?.onBox`) | 1 (L6) | public mutable field, set by `ConnectionProvider` (`lib/providers/connection_provider.dart:604`) | `MP:514` (`BoxFriendLink? boxFriends;`) |
| - | `siblingToUnlink` | 0 live (L17 is not subscribed) | a new record `(deviceId, name)` computed per call, or null | `M/box_alive.dart:22-37` |
| - | `currentUserId` | 0 (1 `context.read`) | `int?` | `MP:697` |
| - | `isDisposed` | 0 (1 read) | `bool` | `MP:1205` |
| - | `hasCachedMessages(id)` | 0 in `frontend/lib` (LSP: tests only) | `bool` | `M/history.dart:15-16` |
| - | `countdownTickNotifier` | 3 `ValueListenableBuilder`s | the `ValueNotifier` itself (externally writable) | `MP:683` |
| - | `boxActionFailures` | 1 stream subscriber | broadcast stream view of the private controller | `MP:606` |
| - | `loadedMessagesForTest` | tests only | `List.unmodifiable` copy | `MP:730` |

Aliasing notes:
- `ChatDetailScreen._ownRows` returns the provider's own list object when every row belongs to the chat (`lib/screens/chat_detail_screen.dart:154-156`), a filtered new list otherwise (`:157-160`), or the unmodifiable cache copy (`:161`).
- No `select`/`Selector` selects the list object itself, so in-place mutation does not hide a change from any selector today; L9's selector returns one `MessageModel` and depends on rows being replaced (`copyWith`) rather than mutated.
- `seedCacheForTest` copies its input (`MP:702`); `_updateCache` stores a new list (`M/history.dart:41-51`); `loadCachedMessages` copies the cache into `_messages` (`M/history.dart:31`). The cache and `_messages` never share a list object in the code read, but they share `MessageModel` elements.

## 6. Creation and wiring

| What | Location |
|---|---|
| Created and provided: `ChangeNotifierProvider(create: (_) => MessagingProvider())`, 6th of 8 in `MultiProvider` (`AuthProvider` `:179`, `SettingsProvider` `:180`, `EncryptionProvider` `:186`, `FriendsProvider` `:187`, `ConversationsProvider` `:188`, `MessagingProvider` `:197`, `ConnectionProvider` `:198`, `PasscodeProvider` `:206`) | `frontend/lib/main.dart:197` |
| Lifetime: app root; `dispose` (`MP:1209`) runs only when the root `MultiProvider` goes away | `frontend/lib/main.dart:177-178` |
| Second construction (dev preview tool, not the app) | `frontend/tool/preview/glass_preview.dart:100-107` |
| `ConversationsScreen.initState`: reference held, `siblingToUnlink` read once | `lib/screens/conversations_screen.dart:235-236` |
| 1 s timer: `removeExpiredMessages()`, `countdownTickNotifier.value++` | `lib/screens/conversations_screen.dart:246-252` |
| Post-frame wiring: `conn.setProviders(… messaging: msg …)` | `lib/screens/conversations_screen.dart:265-279` |
| `msg.setEncryptionProvider(enc)` (also sets `enc.onBoxMediaDestroyed`, `MP:913-914`) | `lib/screens/conversations_screen.dart:282` |
| `msg.setConversationsProvider(convs)` (also sets `convs.onClientVisible`, `MP:942`) | `lib/screens/conversations_screen.dart:283` |
| `msg.receiptsAndTyping = () => settings.receiptsAndTyping` | `lib/screens/conversations_screen.dart:291` |
| `conn.connect(userId, token, baseUrl)` | `lib/screens/conversations_screen.dart:297` |
| `ConnectionProvider.setProviders` stores `_messagingProvider` | `lib/providers/connection_provider.dart:192` (field `:96`) |
| `connect`: `clearAll()` when not a reconnect | `lib/providers/connection_provider.dart:364` |
| `connect`: `onConnect(isReconnect)`, `setCurrentUserId`, `setToken` | `lib/providers/connection_provider.dart:375-377` |
| `connect`: `kickSendPumps()` after the contact store opens | `lib/providers/connection_provider.dart:411,421` |
| `connect`: `kickSendPump(peer)` after a `.then` | `lib/providers/connection_provider.dart:515` |
| Box session → messaging: `consumer = messaging.consumeBoxEntry` | `lib/providers/connection_provider.dart:560-563` |
| Box session callbacks from messaging: `encryptForOwnDevice`, `ownLiveDevices`, `encryptForFriend`, `calmHeld = hasCalmHold`, `friendLiveDevices`, `cachedFriendLiveDevices`, `friendSessionUsable`, `friendAddressLookup = lookupFriendAddresses`, `ownDeviceList`, `friendRevokedDevices` | `lib/providers/connection_provider.dart:565-579` |
| Box session events into messaging: `onBoxReady`, `onJournalJudged = kickSendPumps`, `onAddressesLabelled = kickSendPumps`, `onReadsIdle = onBoxReadsIdle` | `lib/providers/connection_provider.dart:588-595` |
| Messaging fields set: `boxOutbox`, `boxSiblings`, `boxFriends`, `boxFirstContact`, `boxMedia`, `profilePhotos`, `boxAlive` | `lib/providers/connection_provider.dart:602-614` |
| `enc.lookupBoxPeerList = messaging.lookupBoxPeerList` | `lib/providers/connection_provider.dart:615` |
| `setEmitCallback` | `lib/providers/connection_provider.dart:633` |
| `enc.onE2EReady`: `applyStoredBoxLastMessages()`, `rereadOpenChat()`, `kickSendPumps()` | `lib/providers/connection_provider.dart:637,641,661` |
| `enc.onAnchorMoved` → `kickSendPump(peer)` | `lib/providers/connection_provider.dart:673` |
| `enc.onDeviceListInvalidated` → `onDeviceListInvalidated` | `lib/providers/connection_provider.dart:677` |
| Friends ↔ messaging: `boxSendRequest`, `boxAcceptRequest`, `boxDeclineRequest`, `boxEndFriendship` | `lib/providers/connection_provider.dart:694-697` |
| Messaging → friends callbacks: `lookupHandle`, `onBoxContactsChanged`, `onBoxFriendshipMade`, `onBoxFriendshipEnded` | `lib/providers/connection_provider.dart:699-702` |
| `convs.onLocalChatTimerChanged` → `messaging.sendBoxChatTimer` | `lib/providers/connection_provider.dart:703-704` |
| `friends.onRemoveConversationsForUser` → `onFriendshipEnded`, `onConversationsRemovedForUser` | `lib/providers/connection_provider.dart:711,719` |
| `refreshBoxDeviceLists()` | `lib/providers/connection/connection_provider.box.dart:12` |
| `_releaseAccountState` → `clearAll()` | `lib/providers/connection/connection_provider.box.dart:160` |
| `_unwireBox`: box fields set to null | `lib/providers/connection/connection_provider.box.dart:208-215` |
| `applyRefreshedAccessToken` → `setToken` | `lib/providers/connection/connection_provider.lifecycle.dart:133` |
| `disconnect` → `onDisconnect()` (no notify) | `lib/providers/connection/connection_provider.lifecycle.dart:153` |
| `ChatInputBar` registers the composer focus callback | `lib/widgets/input/chat_input_bar.dart:172,196` |

`ConnectionProvider` never calls `addListener` on `MessagingProvider`; it only calls methods and sets fields.

## 7. Tests that pin a notification count or order on `MessagingProvider`

| Test | Location | Pins |
|---|---|---|
| "wiping all local history empties the open chat and the previews" | `frontend/test/providers/messaging_provider_cache_test.dart:155-164` | `onLocalHistoryWiped()` notifies exactly 1 time |
| sibling unlink line (`keepSibling`) | `frontend/test/providers/messaging_provider_box_alive_test.dart:359-362` | `keepSibling(2)` notifies exactly 1 time |
| "a frame from the silent sibling ends the question" | `frontend/test/providers/messaging_provider_box_alive_test.dart:373-381` | a sibling frame notifies > 0 times |

No other test in `frontend/test` or `frontend/integration_test` calls `addListener` on a `MessagingProvider` (`rg -n 'addListener\(' frontend/test frontend/integration_test`, 26 hits, 3 on this class). No test pins the ORDER of a notify relative to a state write. The other counting tests found by the search target other classes (`ConversationsProvider`, `FriendsProvider`, `EncryptionProvider`, `PasscodeProvider`, link controllers).

## Doc drift

| Doc / comment | Says | Code |
|---|---|---|
| `lib/screens/conversations_screen.dart:216-220` | the sibling line is "mirrored from `MessagingProvider.siblingToUnlink` by a listener" | no `addListener`; only `removeListener` at `:362` (removed by `7712d1f0`) |
| `MP:727-728` (`loadedMessagesForTest`) | "the loaded rows INCLUDING the ones [messages] hides" | `messages` hides nothing: `=> _messages` (`MP:692`) |
| `frontend/lib/services/encryption_service.dart:1359-1360` | "`MessagingProvider.messages` folds such rows into the (lxxxi) divider" | same: `MP:692` returns `_messages` unchanged |
| `M/actions.dart:186` | `removeExpiredMessages` is "Called every second by ChatDetailScreen timer" | the only caller is the `ConversationsScreen` timer, `lib/screens/conversations_screen.dart:246-249` |
| `lib/utils/chat_resume_reassert.dart:9` | names `_paginationConversationId` | no such identifier in `frontend/lib` (`rg -n '_paginationConversationId' frontend/lib` = this comment only, `frontend/lib/utils/chat_resume_reassert.dart:9`); the field is `_openConversationId` (`MP:1184`) |
| `M/history.dart:24` | `loadCachedMessages` "calls notifyListeners()" | only when the cache entry is non-empty (`M/history.dart:29`) |
| `M/box_local_rows.dart:22-25` | "once its first history page has landed" | there is no page: `getMessages` reinstalls `_messages` and starts the merge (`M/history.dart:70-75`) |
| `frontend/CLAUDE.md` §2 | "Runtime wiring happens in `ConversationsScreen.initState`" | accurate, with the detail that it runs in a post-frame callback (`lib/screens/conversations_screen.dart:253`) |

No doc under `frontend/docs/e2e-invariants.md`, `docs/contracts/wire.md` or `docs/agents/traps.md` states a rule about `MessagingProvider` notification counts or dispose guards (`rg` for `notifyListeners|_isDisposed|isDisposed|countdownTickNotifier` gives 1 unrelated hit, `docs/agents/traps.md:247`).

## Not verified

- **Runtime counts.** Nothing was run; every number in section 4 is derived from reading.
- **Send pump release path** (`M/box_pump.dart:117-350`): only `_claimWaiter`, `_dropWaiter`, `_holdForGate`, `_setRow` and the tails of `_sendWaiter`/`_sendRamWaiter` were read. The count for a waiting row that is later sent is "≥1 + outcome", not exact.
- **Whether `onBoxReady` fires on every reconnect** or only when the request queue is first published: it is a `BoxSession` callback (`lib/providers/connection_provider.dart:588`); the box session code was not read.
- **Inbound path between `consumeBoxEntry` (`M/box.dart:20`) and `_consumeBoxMessage`**: lines `M/box.dart:20-395` were not read line by line; the claim "no other notify there" rests on the site list (the only sites in `M/box.dart` are `:450,481,491,519,620`).
- **`_reactOverBox` entry lines in `M/actions.dart`** (`addReaction`/`removeReaction`) and a few `~` line numbers in section 4 are approximate (read without line numbers); the notify sites and member definitions are exact.
- **`MessageModel` deep immutability**: the fields read (`frontend/lib/models/message_model.dart:62-69`) are `final`; the rest of the class (e.g. whether `reactions` is a mutable collection) was not read.
- **Widget tests that pin rebuild behaviour implicitly** (for example composer tests asserting the keyboard stays open) were not enumerated; only explicit listener counters were searched.
- **LSP coverage**: the Dart server warned that 1 textual occurrence of `isPartnerRecordingVoice` (`frontend/test/screens/chat_detail_header_status_test.dart:38`) was missing from its result, so its index may be incomplete for tests. Rows L14-L16 and the `addListener` calls on a held field come from text search.
- **User-visible effect of finding 6** (the sibling line not updating) was not reproduced; `frontend/test/widgets/sibling_silent_line_test.dart` tests the widget alone.

## Commands used

All from `C:\Users\olek2\Desktop\fireplace` (`P` = `frontend/lib/providers/messaging_provider.dart frontend/lib/providers/messaging/`):

- `rg -o 'notifyListeners\(\)' $P | wc -l` → 80
- `rg -n 'notifyListeners\(\)' $P | rg -v ':\s*//' | wc -l` → 63; `… | rg ':\s*//'` → 17 lines
- `rg -n 'void notifyListeners|_isDisposed|void dispose|scheduleMicrotask|addPostFrameCallback|Future\.microtask|Timer[.(]|addListener|removeListener' $P`
- `rg -n '_notify\w*\(' $P` → 0
- `rg -n '^\s+[\w<>?, ()]+ get \w+' $P` (getters)
- caller lists: `for n in _markMessageFailed _showBoxRow _replaceBoxRow _setRow _setRowWaiting _addMessageToState …; do rg -n "\b$n\(" $P; done` (declarations filtered out)
- `rg -n 'MessagingProvider' frontend/lib --glob '!…/messaging_provider.dart' --glob '!…/messaging/**'` → 113 lines
- `rg -n 'Consumer\d?<|Selector\d?<|ListenableBuilder|AnimatedBuilder|ProxyProvider' frontend/lib | rg -i messag`
- `rg -n '(messaging|_messaging|_messagingProvider|msg)\??\.(addListener|removeListener)|boxActionFailures|countdownTickNotifier' frontend/lib frontend/test`
- `rg -n '_onMessagingForSilentLine|_siblingToUnlink\b' frontend/lib`; `git log --oneline -S'addListener(_onMessagingForSilentLine' -- frontend/lib/screens/conversations_screen.dart`; `git show 7712d1f0 -- frontend/lib/screens/conversations_screen.dart`
- `rg -n 'messageGoneWatch|goneWatch' frontend/lib`
- `lsp references --file frontend/lib/providers/messaging_provider.dart --line 152 --symbol MessagingProvider --timeout 180` → 322 references (saved: `.planning/messaging-refactor/tools/notify_lsp_class.txt`)
- `lsp references` one at a time for `messages`, `replyingToMessage`, `editingMessage`, `showPingEffect`, `currentUserId`, `isPartnerTyping`, `isPartnerRecordingVoice`, `isRecordingVoice`, `countdownTickNotifier`, `messageById`, `isDisposed`, `boxActionFailures`, `calmHoldState`, `cachedMessagesFor`, `hasCachedMessages`, `loadCachedMessages`, `getMessages`, `siblingToUnlink`, `sendWaitReason`, `boxFriendPending` (saved: `.planning/messaging-refactor/tools/notify_lsp_members.txt`)
- `rg -n '_messagingProvider|messaging\b[.?]' frontend/lib/providers/connection_provider.dart frontend/lib/providers/connection/`
- `rg -n 'ProxyProvider|ChangeNotifierProvider' frontend/lib`
- `rg -n 'addListener\(' frontend/test frontend/integration_test`; `rg -n 'notifyCount|listenerCalls|notif\w*(Count|Calls)|\bnotified\b|hasListeners|(count|calls|fired)\+\+' frontend/test`
- `rg -n -o '.{0,140}(notifyListeners|_isDisposed|isDisposed|countdownTickNotifier|…).{0,200}' frontend/CLAUDE.md frontend/docs/e2e-invariants.md docs/agents/traps.md docs/contracts/wire.md`
- `rg -in 'progress' $P` → 1 hit (`MP:686`)

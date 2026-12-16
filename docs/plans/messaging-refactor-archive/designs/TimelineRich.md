# Seam A, design "TimelineRich": `ChatTimeline`, one named operation per use case

Paths are under `frontend/lib/providers/`; `MP` = `messaging_provider.dart`, `M/x` = `messaging/messaging_provider.x.dart`, `CP` = `connection_provider.dart`. Counts re-derived by grep (39 write lines to `_messages`, 63 `notifyListeners()`). Nothing was run or edited.

## 1. Interface
```dart
// lib/providers/messaging/chat_timeline.dart: no `part of`, no import of messaging_provider.dart
abstract interface class ChatListPort {            // adapter wraps ConversationsProvider (nullable target, set where MP:940 sets it)
  int? get activeConversationId;                   // carries today's test override (MP:176-181, :884)
  bool get isClientVisible;                        // null target answers true (M/box_store:158 refuses only `== false`)
  int? lastMessageIdOf(int conversationId);
  void setLastMessage(int conversationId, MessageModel? row);
  void pruneExpiredLastMessages();
  void onLocalHistoryWiped();
}
abstract interface class ShownRowsPort {           // adapter wraps EncryptionProvider (target set where MP:912 sets it)
  MessageModel enrichReply(MessageModel row, Iterable<MessageModel> rows); // utils/reply_preview_helper.dart:363
  void cacheShown(MessageModel row);               // EncryptionProvider.cacheDecryption
  void persist(MessageModel row);                  // fire-and-forget plaintext record write (today M/decrypt:254)
}
enum TimelineReset { freshConnect, reconnect, signOut }

final class ChatTimeline implements Listenable {   // hand-written listener list, NOT ChangeNotifier (risk 1)
  ChatTimeline({required ChatListPort chatList, required ShownRowsPort shown, DateTime Function() now = DateTime.now});
  // reads (replace the 56 read sites)
  List<MessageModel> get rows;                     // the live list, as MP:692
  int? get viewingConversationId;                  // activeConversationId ?? open id (the 10 `??` sites, e.g. M/box_store:362)
  MessageModel? rowById(int id);  MessageModel? outgoing(String tempId);
  MessageModel? rowByWire(int conversationId, int senderId, String wireId, {bool unsavedAndCache = false});
  bool hasWaitingIn(int conversationId);  bool isDeleted(int id);  MessageModel? unsaved(int id);
  bool isWarm(int conversationId);  List<MessageModel> cached(int conversationId);
  // operations: the table in section 3. All synchronous, none returns a Future.
  void reset(TimelineReset kind);                  // one exhaustive switch; never notifies
  @visibleForTesting void seedForTest(int conversationId, List<MessageModel> rows);
  @visibleForTesting void seedCacheForTest(int conversationId, List<MessageModel> rows);
}
```
- **Notification:** each operation calls the module's own listeners zero, one or two times, at the position in the table. No operation takes a `notify:` flag.
- **Facade link:** `late final ChatTimeline timeline = ChatTimeline(...)..addListener(notifyListeners);`. The facade observes the module; the module never references the facade.
- **`reset(freshConnect)`:** clears rows, deleted ids and unsaved (`MP:1046-1047`, `:1081`); keeps the cache and the open id.
- **`reset(reconnect)`:** touches none of the five fields (`MP:1088-1112`).
- **`reset(signOut)`:** clears rows, cache, deleted ids and unsaved (`MP:1129-1131`, `:1147`); keeps the open id, because `clearAll` has no line for `_openConversationId`.
- The facade's single notify per reset stays in the facade (`MP:1114`, `:1178`).

## 2. Usage
- **Facade flows** call operations where the inline statements are today. Example, `sendGif` (`M/send:368-379`): `timeline.addOutgoingMedia(row); _clearReplyingToAfterSendStart(); notifyListeners();`.
- **Other modules** (outbound, inbound, pump) take `ChatTimeline` in their constructor.
- **UI** keeps listening to `MessagingProvider` through phases 2 and 3 and calls `messaging.timeline.showCached(id)` and similar directly. `messages` stays on the facade by contract.
- **Test without `MessagingProvider`:**
```dart
test('open: one notice, cache snapshot only after it', () {
  final list = FakeChatList()..activeConversationId = 7;
  final t = ChatTimeline(chatList: list, shown: FakeShownRows());
  t.seedCacheForTest(7, [msg(1, 7)]);
  t.seedForTest(7, [msg(1, 7), msg(2, 7)]);         // rows the open chat holds
  final seen = <int>[];
  t.addListener(() => seen.add(t.cached(7).length));
  t.open(7);
  expect(seen, [1]);                                // notified once, cache still stale (M/history:113 before :114)
  expect(t.cached(7).length, 2);
});
```

## 3. State it owns, and the write-site table
- **Moves out of `MP`:** `_messages` (`:437`), `_openConversationId` (`:441`), `_conversationCache` (`:447`), `_deletedMessageIds` (`:451`), `_boxUnsaved` (`:477`).
- **Moves with them:** `_updateCache`, `_patchMessageInCache`, `_byTimeThenId` (`M/history:40-63`, `:123`) and `_reEnrichAllReplyQuotes` (`MP:758-765`).
- **Stays:** `_replyingToMessage`, `_editingMessage` (`MP:454`, `:458`): composer state, until optional PR 2.
- **Stays:** `_pendingEdits` (`MP:463`): belongs to the edit-over-box flow (`M/box_actions:873-894`).
- **Stays:** `_boxSessionEpoch` (`MP:482`, inbound guard); the typing and recording maps (cleared in the "stored row shown" flow, `M/history:163-170`); `_showPingEffect`.

| # | Today's write-site group | Operation | Notifies |
|---|---|---|---|
| 1 | Open a chat: `M/history:96-114` (from `getMessages` `:71`) | `open(cid)` | Yes, once, always; cache snapshot after it |
| 2 | Warm resume: `M/history:27-34` | `bool showCached(cid)` | Yes, iff the cache had rows; rows are a copy |
| 3 | Chat closes: `MP:1182-1186` | `close()` | Yes, always |
| 4 | Stored rows merged: `M/box_local_rows:80-87` | `mergeStored(cid, rows)` (drops held, deleted, expired) | Yes, iff a row was missing; cache snapshot before the re-enrich |
| 5 | Optimistic text: `M/send:65-69` | `addOutgoing(row)` | Yes, once; the facade nulls the reply target first, silently |
| 6 | Optimistic ping: `M/send:103-105` | `addOutgoing(row)` | Yes, once; the facade sets `_showPingEffect` first |
| 7 | Optimistic image, video, GIF, file: `M/send:130-141`, `:298-313`, `:368-379`, `:436-447` | `addOutgoingMedia(row)` | **No**: the reply clear notifies between add and notify (`MP:802-807`), so both notifies stay in the flow. Yes after PR 2 |
| 8 | Optimistic voice: `M/send:232-238` | `addOutgoingVoice(row)` (add, then chat-list preview) | **No**, as row 7 |
| 9 | Retry flips to sending: `M/send:603`, `:623`, `:644`, `:671`, `:706`, `:1082`; pump claim `M/box_pump:359` | `markSending(tempId)` | Yes, iff the row is held |
| 10 | Send failed: `M/send:996-1006` (25 callers) | `markFailed(tempId)` | Yes, always, also with no row |
| 11 | Waiting flag: `M/box_pump:475-493` (6 callers) | `setWaiting(tempId, waiting)` | Yes, iff the row is held |
| 12 | Media geometry: `M/send:179-188` | `setMediaGeometry(tempId, preview)` | Yes, iff held |
| 13 | Upload done: `M/box_media_send:238-250` | `setUploadedMedia(tempId, ...)` | Yes, iff held |
| 14 | Delete a failed unsent row: `M/actions:51-56` | `removeUnsent(row)` | Yes, once; cache snapshot before it |
| 15 | Pump drops a stored waiter: `M/box_pump:380-387` | `removeOptimistic(tempId, cid)` | Yes, iff a row left |
| 16 | Stored row shown, sent or received: `M/history:134-149` | `placeStored(msg, ownUserId)` | **No**: the flow's notify (`M/history:171`) also covers typing, fires for closed chats, and a countdown notify can precede it [map, notify.md section 4] |
| 17 | Cache after that notify: `M/box_send:488-492`, `M/box_store:383-385` | `cacheViewed(cid)` | No |
| 18 | Countdowns start: `M/box_store:157-192` | `startCountdowns(cid, ownUserId)` | Yes, iff one started; per row `cacheShown` then `persist`, then cache, then notify |
| 19 | An action changed a row: `M/box_actions:496-505` | `replaceRow(updated)` | Yes, always (also when only the cache or disk holds it) |
| 20 | Optimistic edit: `M/actions:109-118` | `applyEdit(edited)` | **No**: `cancelEditMessage` notifies in between (`MP:997-1002`, `M/actions:119-120`). Yes after PR 2 |
| 21 | Edit reverted: `M/actions:131-153` | `restoreEdited(original)` | Yes, always; `persist` unless deleted, then preview, then notify |
| 22 | Quote words cleared: `M/box_actions:766-783` | `Map<int, MessageModel> clearQuotesOf(cid, senderId, wireId)` | Yes, iff an open-chat row changed |
| 23 | Delete for me: `M/events:97`, `:115-145` | `deleteForMe(id, cid)` | Yes, always; cache after it |
| 24 | Delete for everyone: `M/box_actions:727` plus row 23 | `deleteForEveryone(id, cid)` (also drops unsaved) | Yes, as row 23 |
| 25 | Clear one chat: `M/events:27-38` | `clearChat(cid)` | Yes, always; cache entry removed AFTER it |
| 26 | Unfriend or block: `M/events:50-54` | `dropChats(ids)` | Yes, always; cache removed BEFORE it |
| 27 | Expiry sweep: `M/actions:187-203` | `sweepExpired()` | Yes, iff a row or a cache entry expired |
| 28 | Wipe all local history: `MP:1193-1200` | `wipeAll()` (rows, cache, chat-list wipe) | Yes, once, after the chat-list call |
| 29 | Unproven record held or settled: `M/box_store:323`, `:338` | `holdUnsaved(msg)`, `settleUnsaved(id)` | No |
| 30 | The three resets | `reset(kind)` | No |

- All 39 write lines map to a row; `MP:762` (re-enrich) is internal to rows 1, 4, 19, 20 and 21.
- Row 9: `:1082` leaves `waitingToSend` alone, but waiting rows returned at `M/send:1054-1057`, so one operation fits all seven sites.
- Rows 5 and 6 share one operation: the facade line moves one statement up, and no call sits between the two statements today.

## 4. What it hides
- The two-level store (open rows plus a per-chat cache) and the per-site cache rule: snapshot or patch-in-place, before or after the notify, guarded by `containsKey` or not.
- The filters: deleted ids, expiry, the "viewing" rule, the sort.
- Reply-quote re-enrichment after every structural change.
- That a row change must also patch the unsaved copy (`M/box_store:184`, `M/box_actions:500`, `:778-781`).
- That the chat-list preview follows the rows (`M/events:117-131`, `:148-157`).
- Which of the three resets clears which field.

## 5. Migration
**PR 0 (precondition, not this seam).** The facade safety tests for "count and order of notifications per flow" (program section 3.3). Today only 3 tests count notifications on the class [map, notify.md section 7].

**PR 1: `ChatTimeline`, five fields.**
1. Commit 1: the interface, the two ports and their adapters, plus a temporary part file `messaging_provider.timeline_adapter.dart` that implements every operation on the facade's own fields. The 39 write lines and the read sites in the 10 part files are rerouted to `timeline.`. No test changes.
2. Commit 2: `chat_timeline_test.dart` against the interface, built over the adapter. One test per table row asserts a log of port calls, notifications, and the cache as seen inside each notification. Each is red under a named mutant:
   - cache snapshot moved before the notify in `open`; `markFailed` silent without a row;
   - `reset(freshConnect)` clears the cache; `reset(signOut)` keeps deleted ids;
   - `dropChats` keeps the cache; `showCached` aliases the cache list; `mergeStored` unsorted;
   - `clearQuotesOf` notifies on no change; `placeStored` adds to a chat not viewed.
3. Commit 3: the real class takes the fields and the adapter is deleted. The test diff is imports and `setUp` only.

**Forward count in PR 1: 33 → 32** (baseline 33 [map, surface.md section 5]). Commit 3:
- moves the 9 lib call sites of `cachedMessagesFor`, `loadCachedMessages`, `clearMessages`, `removeExpiredMessages` and `messageById` to `messaging.timeline`;
- renames 76 test call sites in 20 files (those members plus `hasCachedMessages`, `seedCacheForTest`, `seedMessagesForTest`, `cacheMessageForTest`), under the mutant ledger;
- removes two members counted today (`hasCachedMessages`, `seedMessagesForTest`) and adds one (`loadedMessagesForTest`).

Stay on the facade in PR 1:
- `messages` (contract).
- `loadedMessagesForTest`: the composer fake reads it (`test/widgets/input/chat_input_bar_attachment_test.dart:227`), and composer tests need the owner's OK.
- `getMessages`, `deleteMessage`, `editMessage`, `clearChatHistory`, `onConversationsRemovedForUser`, `onLocalHistoryWiped`, `rereadOpenChat`: flows with their own logic.

Fakes and tear-offs in PR 1:
- None of the 4 fakes overrides a member that moves. They override `refreshBoxDeviceLists`, `clearAll`/`onConnect`, the typing getters, and `notifyListeners`.
- No tear-off changes. The closures handed out at `CP:558-615` name no timeline member; `CP:641` (`rereadOpenChat`) and `CP:719` (`onConversationsRemovedForUser`) are direct calls to flows that stay.

**PR 2 (optional; the lead decides against the composer seam).** `_replyingToMessage`, `_editingMessage` and `_composerFocusRequest` (`MP:965-1002`) join the module.
- Rows 7, 8 and 20 become self-notifying.
- `open`, `clearChat`, `wipeAll` and `reset` drop the targets themselves (`M/history:98-103`, `M/events:29-34`, `MP:1055-1056`, `:1100-1101`, `:1139-1140`).
- 19 lib and 66 test call sites move; forward count 32 → 29 (`replyingToMessage`, `editingMessage`, `setComposerFocusRequest` leave).

## 6. Risks
1. **A listener's throw is swallowed.** `ChangeNotifier` catches listener errors (Flutter `change_notifier.dart:434-437`). `_ThrowingVideoMessaging` throws from an overridden `notifyListeners` and expects it to escape `sendVideoMessage`, so the module's listener loop must not catch. Caught by that existing composer test, plus a module test "a listener's throw escapes the operation".
2. **State at a notification differs.** Three statements move by one position: the reply and edit target drop moves before the row removal in `clearChat` (`M/events:27-34`); `_deletedMessageIds.add` moves after the synchronous quote clear (`M/events:97-105`); `_boxUnsaved.remove` moves inside `deleteForEveryone`. Nothing reads these in between today; I checked the quote clear (`M/box_actions:745-783`) and the media callback (`MP:917-925`). Caught by the PR 0 per-flow snapshot tests and the port-call logs of commit 2.
3. **Cache one step stale.** Four sites notify before the cache write, and three UI readers call `cachedMessagesFor` (`chat_detail_screen.dart:161`, `user_card_screen.dart:402`, `shared_media_section.dart:157`). "Tidying" the order changes what they see. Caught by the test in section 2, repeated for rows 17, 23 and 25.
4. **Notification count.** Row 10 notifies with no row; row 16's flow notifies for a closed chat; row 19 notifies when nothing on screen changed. Removing any of these changes rebuild counts. Caught by one count test per row.
5. **Reset drift.** Resetting the open id on sign-out, or the cache on a fresh connect, changes which chat is "viewing" after the next sign-in. App code always runs `clearAll` before `onConnect(false)` [map, fields.md finding 5], so only tests see the difference between those two kinds. Caught by three `reset` tests, one per kind, each with a mutant.
6. **Re-entrancy.** `setLastMessage` notifies `ConversationsProvider` synchronously inside rows 8, 19, 20, 21, 23 and 25, and a listener there may call back into the module. The module keeps no "in operation" flag and no lock, so it cannot deadlock. Caught by a nested-operation test.
7. **Order of persisted writes.** `persist` is called at today's statement positions (per row in row 18, before the preview in row 21). Caught by the port-call log.
8. **Live list.** `rows` must stay the same growable list, and a changed row must be a new object (`copyWith`), since one selector depends on that [map, notify.md section 5]. `test/providers/messaging_provider_cache_test.dart:65` adds to the list and `chat_detail_screen.dart:154` hands it to the list view. Caught by that test, plus an identity test.
9. **Ports before wiring.** The module exists before `MP:912` and `:940` assign the providers, so the adapters must behave like today's `?.` calls. Caught by the 73 test files that build the bare class [map].

No operation is async, so no `await` or microtask hop can be added on a send path.

## 7. Trade-offs, and when not to choose this
- **For:** a caller cannot forget a cache update, an unsaved patch, a re-enrich or a notify. The three resets become one switch. Every notification has a named owner and a test.
- **Against:** 30 operations, and the interface freezes today's accidents as API: two cache orders, three silent "add" variants, notifies with no change.
- **Against:** the silent operations (rows 7, 8, 16, 17, 20, 29, 30) still depend on the flow notifying. That is the code's real shape, but it is the weak spot of this design.
- **Against:** PR 1 is large (about 95 rerouted sites and 76 test renames) and cannot be cut smaller, because one field cannot move without the operations that write it.
- **Do not choose it if** inbound and outbound modules will own "show a row" themselves: rows 16 to 18 then belong there and a narrower store is better.
- **Do not choose it if** the notifier will be split per chat soon (the notification table is thrown away), or if the lead rejects a chat-list port inside the timeline.
- **What I would prefer:** this shape with the composer targets inside from PR 1, so there are no silent add or edit operations. After phase 3, one behavioural PR would collapse the variants: one `addOutgoing`, cache always before the notify, no notify without a change, `rows` unmodifiable.
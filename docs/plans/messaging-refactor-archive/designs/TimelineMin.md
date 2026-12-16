# Seam A, minimal design: `OpenChatTimeline`, a RAM row store that never notifies

This is the final version; it supersedes my two earlier drafts. Paths are under `frontend/lib/`; `M/x` = `providers/messaging/messaging_provider.x.dart`. Every `file:line` below was opened. No test or build was run and no file was written.

## 1. Interface

```dart
// lib/services/messaging/open_chat_timeline.dart: no `part of`, no Flutter import.
final class OpenChatTimeline implements TimelineRead {
  OpenChatTimeline();                     // zero dependencies: RAM only; `now` rides in the change
  int apply(TimelineChange change);       // mutation 1: returns rows touched; NEVER notifies, never async
  void reset(TimelineReset scope);        // mutation 2: the only reset. There is no third.
}
abstract interface class TimelineRead {   // the ONE read surface
  List<MessageModel> get rows;            // the LIVE list, as MP:692 hands out today
  int get openConversationId;             // -1 = none (MP:441)
  MessageModel? rowById(int id);          // MP:743-748
  bool hasCache(int conversationId);      // M/history.dart:16-17
  List<MessageModel> cached(int conversationId);         // unmodifiable COPY, M/history.dart:22-23 (UI)
  Iterable<MessageModel> cachedRows(int conversationId); // no copy, for M/box_actions.dart:467,652
  bool isDeleted(int id);                 // _deletedMessageIds.contains
  MessageModel? unsaved(int id);          // M/box.dart:127, M/box_relay.dart:276, M/box_sibling_read.dart:23
  Iterable<MessageModel> get unsavedRows; // M/box_actions.dart:466
}
enum TimelineReset { freshConnect, signOut, chatClosed, historyWiped }
enum RowCopy { open, cache, unsaved }
sealed class TimelineChange {}
final class OpenChat   extends TimelineChange { conversationId, rows, now }  // M/history.dart:97,104-111: id, filter deleted+expired, sort, NEW list
final class ShowRows   extends TimelineChange { rows, {sort} }               // NEW list: M/history.dart:31, M/box_local_rows.dart:81
final class AddRow     extends TimelineChange { row }                        // in place: M/send.dart:65
final class PutRow     extends TimelineChange { row, viewing, ownUserId }    // M/history.dart:134-149
final class Edit       extends TimelineChange { copies, conversationId?, where, update, {all = false} }
final class DropRows   extends TimelineChange { where, {all = true} }        // removeWhere; all:false = M/actions.dart:51
final class CacheChat  extends TimelineChange { conversationId, now, {onlyIfWarm} } // _updateCache, M/history.dart:39-51
final class DropCache  extends TimelineChange { conversationId }             // M/events.dart:38,52
final class ExpireCaches extends TimelineChange { now }                      // M/actions.dart:191-198
final class MarkDeleted  extends TimelineChange { id }                       // M/events.dart:97
final class HoldUnsaved / ReleaseUnsaved extends TimelineChange { row | id } // M/box_store.dart:323,338; M/box_actions.dart:727
final class SeedCache  extends TimelineChange { conversationId, rows }       // @visibleForTesting, replaces MP:701-703
```

`Edit` rules, which the code forces:
- `all: false` edits the first match only, like `indexWhere` (`M/send.dart:180-182,999-1001`, `M/box_pump.dart:486-488`, `M/box_actions.dart:497-498`).
- `all: true` edits every match in index order and writes only when the result is `!=` (`MP:758-765`, `M/box_store.dart:168-180`).
- `copies` picks the RAM copies; with several, the order is open, cache, unsaved, and `update` runs once per copy (`M/box_actions.dart:497-500`).

**Listeners: none.** The module is not a `Listenable` and has no callback slot.

**How the notification count and order stay identical:**
- All 63 `notifyListeners()` calls (`notify.md` table) stay on `MessagingProvider`, textually where they are. The move replaces only the field statements around each call with synchronous `timeline.apply(...)`.
- The four notify-before-cache-write sites keep their shape because cache writes are separate changes: `apply(OpenChat)` → re-enrich → `notifyListeners()` → `apply(CacheChat)` reproduces `M/history.dart:105-114`. The same holds for `M/events.dart:37→38`, `M/events.dart:134→136-145` and `M/box_send.dart:483→488-491`.
- Conditional notifies branch on the `int` that `apply` returns instead of `idx != -1` (`M/box_media_send.dart:238-250`, `M/box_pump.dart:380-386`).

## 2. Usage

- **Facade.** `MessagingProvider({OpenChatTimeline? timeline}) : timeline = timeline ?? OpenChatTimeline();`. Today there is no constructor (`main.dart:197`). Three fakes declare none; `_Messaging(this.log)` (`test/providers/connection_provider_lifecycle_test.dart:143`) keeps its implicit `super()`. `List<MessageModel> get messages => timeline.rows;` stays, as the contract requires, and stays live: `test/providers/messaging_provider_cache_test.dart:65` does `provider.messages.add`.
- **Send** (`M/send.dart:65-69`): `timeline.apply(AddRow(temp)); _replyingToMessage = null; notifyListeners();`. `_markMessageFailed` (`M/send.dart:997-1006`) becomes `apply(Edit({open}, byTempId, toFailed))` followed by an unconditional notify.
- **Receive** (`_addMessageToState`, `M/history.dart:128-172`): `apply(PutRow(msg, viewing: active ?? timeline.openConversationId, ownUserId: _currentUserId))`. The `ConversationsProvider` writes, typing clears and the single notify at `:171` stay in the flow. The caller computes `viewing` because `_effectiveActiveConversationId` reads `ConversationsProvider` (`MP:176-178`). `_storeBoxMessage` keeps its order: epoch check, `apply(HoldUnsaved)`, show (`M/box_store.dart:318-325`).
- **Actions.**
  - `_showBoxRow` (`M/box_actions.dart:496-505`): `apply(Edit({open, cache, unsaved}, cid, byId, (_) => updated))`, then `cacheDecryption`, last-message update, re-enrich and notify, unchanged.
  - `_clearBoxQuotes` (`M/box_actions.dart:766-783`): three `apply(Edit(..., all: true))` calls, one per copy; its `shown` map collects open rows only.
  - Re-enrich: `apply(Edit({open}, all, _enrichReplyPreview, all: true))`; the closure keeps reading the live `timeline.rows` (`MP:751-756`).
- **UI.** `cachedMessagesFor(id)` becomes `messaging.timeline.cached(id)` at `screens/chat_detail_screen.dart:161`, `screens/user_card_screen.dart:402` and `widgets/user_card/shared_media_section.dart:157`; `messageById` becomes `timeline.rowById` at `screens/chat_detail/scroll.dart:114`. Widgets keep listening to `MessagingProvider`; the listener set does not change.
- **Test sketch, without `MessagingProvider`:**

```dart
test('a row replaced by id changes in the open list, its warm cache and the unsaved copy', () {
  final t = OpenChatTimeline()
    ..apply(OpenChat(10, [msg(1, 10)], now))..apply(CacheChat(10, now))..apply(HoldUnsaved(msg(1, 10)));
  final before = t.rows;
  expect(t.apply(Edit(RowCopy.values.toSet(), 10, (m) => m.id == 1, (_) => edited)), 3);
  expect(identical(t.rows, before), isTrue);            // in place, not a new list
  expect([t.rows.single, t.cached(10).single, t.unsaved(1)], everyElement(edited));
  t.reset(TimelineReset.signOut);
  expect(identical(t.rows, before), isFalse);           // a reset hands out a NEW list (MP:1129)
  expect([t.rows, t.cached(10), t.unsavedRows], everyElement(isEmpty));
  expect(t.openConversationId, 10);                     // signOut keeps the id, as MP:1128-1179
});
```

## 3. State it owns

Five fields leave `messaging_provider.dart`: `_messages` (`MP:437`), `_openConversationId` (`MP:441`), `_conversationCache` (`MP:447`), `_deletedMessageIds` (`MP:451`), `_boxUnsaved` (`MP:477`).

`_boxUnsaved` belongs here because it is a third RAM copy of a row, patched in lockstep with the other two (`M/box_actions.dart:497-500,776-781`; `M/box_store.dart:179-184`).

`reset` replaces the row lines of the three hand-written lists and the two smaller clears with one table:

| scope | rows | cache | deleted | unsaved | openId | today |
|---|---|---|---|---|---|---|
| `freshConnect` | new `[]` | keep | clear | clear | keep | `MP:1046-1047,1081` |
| `signOut` | new `[]` | clear | clear | clear | keep | `MP:1129-1131,1147` |
| `chatClosed` | new `[]` | keep | keep | keep | -1 | `MP:1183-1184` |
| `historyWiped` | new `[]` | clear | keep | keep | keep | `MP:1193-1194` |

A same-user reconnect makes no call: `MP:1088-1112` touches none of the five.

What stays on the facade or in other seams, and why:
- `_boxSessionEpoch` (`MP:482`) is a receive guard, not row data (`M/box_store.dart:293-296`).
- `_replyingToMessage`, `_editingMessage`, `_pendingEdits`, the typing maps and `_showPingEffect` are composer and indicator state.
- `_effectiveActiveConversationId` (`MP:176`) depends on `ConversationsProvider`.
- All persistence stays in the flows: `_persistDecryptedContent`, `purgeLocalPlaintext`, `dropBoxUnsent`, `cacheDecryption`, `clearBoxUnsent` (`MP:1161-1164`). The module is RAM only, so it needs no encryption port; that port belongs to the send, receive and history seams.

## 4. What it hides

- That a row lives in up to three RAM places, and the write order among them.
- Which writes replace the list object and which mutate it in place. Seven sites reassign `_messages` (`MP:1046,1129,1183,1193`, `M/history.dart:31,105`, `M/box_local_rows.dart:81`), and the UI returns that reference to the list view (`screens/chat_detail_screen.dart:153-156`).
- That cache lists are always copies, never aliases of `rows` (`M/history.dart:31,40`), and are mutated in place only internally (`M/history.dart:62`, `M/actions.dart:195`, `M/box_actions.dart:775`).
- The open-chat filter and the sort, whose only two users move in (`M/history.dart:111,123-126`, `M/box_local_rows.dart:81`).
- The cache rule "empty means remove the entry" (`M/history.dart:46-50`).
- The temp-row replacement rule (`M/history.dart:134-148`).
- Which scope clears what (the table above).

## 5. Migration

Each PR is the three commits. In commit 1 the adapter is `messaging_provider.timeline_adapter.dart` (`part of`), implementing `apply`, `reset` and `TimelineRead` over the old fields.

| PR | Moves | Tests, fakes, tear-offs |
|---|---|---|
| A1 | Types and the read side: reads go through `timeline.*`. Deleted from the facade: `hasCachedMessages`, `cachedMessagesFor`, `messageById`, `loadedMessagesForTest`, `cacheMessageForTest`. | Under the mutant ledger: 3 `cachedMessagesFor` test files and 2 `hasCachedMessages` files. `_ThrowingVideoMessaging` reads `timeline.rows` (`test/widgets/input/chat_input_bar_attachment_test.dart:227`): a composer test, so `composer-media.md` and the owner's OK apply. |
| A2 | Resets: one `reset(scope)` at the position of the first statement it replaces, in each of the four places. | One test per scope and column. Mutants: a scope keeps `unsaved`, keeps `deleted`, clears the cache on `freshConnect`, or resets `openId` on `signOut`. `_Messaging` is untouched. |
| A3 | Cache, deleted and unsaved writes (all 22 sites my grep found, minus the 6 reset lines). `seedCacheForTest` is deleted. | 5 `seedCacheForTest` test files and `tool/preview/glass_preview.dart:125` move to `apply(SeedCache)`. Mutants: `CacheChat` aliases `rows`; an empty filter keeps the entry; `Edit` skips `unsaved`. |
| A4 | Row writes (38 statements in my grep; `fields.md` counts 39): 8 `AddRow`, 2 `ShowRows`, 1 `OpenChat`, 3 `PutRow` lines, 17 `Edit`, 7 `DropRows`. The fields and the adapter are deleted. `seedMessagesForTest` stays (13 test files): it runs `_installChat` with its notify. | No tear-off changes. Mutants: `ShowRows` reuses the list; `PutRow` keeps the temp row; `OpenChat` skips the deleted filter; `Edit` with `all: false` edits two rows. |

Two things the lead must settle before A1:
- **Forward count.** Of the 33 counted forwards (`surface.md` §5), this seam holds three: `messages` (kept by contract), `hasCachedMessages` (deleted in A1) and `seedMessagesForTest` (kept). Only A1 lowers the metric; A2 to A4 are neutral. Either accept that for this seam or merge the four PRs into fewer.
- **Notification-order test.** No test pins the order of a notify against a state write today (`notify.md` §7). A facade safety test that reads `timeline.cached()` inside a listener, for chat open and delete-for-me, must exist before A1.

## 6. Risks

| Risk on a device | Caught by |
|---|---|
| A change bundles a cache write with the row write, so a listener sees a fresh cache inside the notify (stale today, `screens/chat_detail_screen.dart:161`). | The pre-A1 facade test above. |
| `ShowRows` or `reset` clears in place instead of replacing the list, or `AddRow` replaces it; a held reference then changes under the list view. | Module identity tests (`identical(before, t.rows)`), one per change kind. |
| `Edit` with `all: false` re-finds the row by predicate, where today an index is captured and then written. Every such write precedes any `await` on its path today (`M/send.dart:583-706`, first `await` at `:679` after the write at `:671`; `M/actions.dart:82-109`). | Module test with two rows sharing a `tempId`; review rule: no `await` between the read and `apply`. |
| `_startBoxCountdowns` interleaves per row: row write, `cacheDecryption`, unsaved patch, persist start (`M/box_store.dart:179-185`). With `Edit(all: true)` all row writes come first. The persist prefix reads only its argument (`M/decrypt.dart:254-276`, opened to `:276`). | Facade test: two countdown rows, assert the order of record writes and that each unsaved copy carries its deadline. |
| `_clearBoxQuotes` update closure also runs for cache and unsaved rows, so `shown` grows and the notify at `M/box_actions.dart:783` fires when it did not before. | Facade test: delete a message quoted only by a cached row of a chat that is not open; expect 0 extra notifies. |
| A stale read stores into the new session if `HoldUnsaved` moves above the second epoch check (`M/box_store.dart:318-323`). | The facade test "clearAll in the middle of a read", red under M04/M05. |
| `PutRow` gets `viewing` computed at a different moment than `M/history.dart:129,138`. | Facade test: receive while the active id is null and `openConversationId` matches. |
| `removeExpiredMessages` (`M/actions.dart:187-203`) allocates two change objects per second (`screens/conversations_screen.dart:246-249`). | No behaviour test; a micro-benchmark in A3. |

- **Reset position is not a risk.** The helpers between the first and last row statement of both lists touch none of the five fields: `M/box_receipts.dart:98-103,350-356`, `services/box/box_device_list_refresh.dart:79-85`, `MP:284-294`. There is no notify or `await` in between.
- **No notification-count or deadlock risk in this seam.** The module holds no lock, no future and no listener.

## 7. Trade-offs, and when not to choose this

- **Two methods, 13 change types.** The surface is narrow in members but wide in data. The `where`/`update` closures and the `all` flag keep row predicates in the flows.
- **The module cannot notify.** Once send or receive code leaves `MessagingProvider`, it needs a notify port that is not this module. If one is added here later, it must be a hand-rolled single-slot signal, not a `ChangeNotifier`: `ChangeNotifier.notifyListeners` catches listener exceptions (Flutter `foundation/change_notifier.dart:434-437`), which would swallow the throw `_ThrowingVideoMessaging` relies on at `M/send.dart:313`.
- **`ChatDetailScreen` still rebuilds on all 63 calls.** This design fixes ownership and resets, not rebuild cost.
- **The live list stays public** (`rows`), so tests and widgets can still mutate it.
- **Do not choose this** if the lead wants seam A to deliver per-chat listening, to lower the forward count in every PR, or to have the timeline own persistence order (record write, then show).
- **What I would prefer without the constraint:** named methods per flow (`openChat`, `showSent`, `showReceived`, `replaceEverywhere`, `startCountdowns`) plus a single-slot signal owned by the timeline. The notify-before-cache order and the per-row interleave would then be encoded once inside the module instead of at the call sites.
# Seam A, REDUCER design: `MessageTimeline`

Abbreviations as in the docs (`MP`, `M/x.dart`). `[map]` marks a line taken from `fields.md` or `notify.md` without opening it; everything else I opened. Nothing was written or run.

## 1. Interface

```dart
// lib/messaging/timeline/ : no `part of`; imports MessageModel and foundation only.
sealed class TimelineEvent { const TimelineEvent(); }
// chat lifecycle
final class ChatOpened(int conversationId, {Iterable<MessageModel>? rows});      // _installChat, M/history.dart:96-115
final class CacheShown(int conversationId);                                      // loadCachedMessages, M/history.dart:27-34
final class StoredRowsMerged(int conversationId, List<MessageModel> missing);    // M/box_local_rows.dart:80-87
final class ChatClosed();                                                        // clearMessages, MP:1182-1186
// local echo + send-queue updates (matrix-rust-sdk: NewLocalEvent / RetryEvent / SendError / MediaUpload / SentEvent)
final class LocalEchoAdded(MessageModel echo);                                   // M/send.dart:65,103,130,232,298,368,436
final class EchoStatusChanged(String tempId, MessageDeliveryStatus s, {bool? waiting}); // M/box_pump.dart:486-492; M/send.dart:603-607,623-627,644-648,671-675,706-710,1082-1085
final class EchoFailed(String tempId);                                           // M/send.dart:999-1005
final class EchoMediaPatched(String tempId, MediaPatch patch);                   // M/send.dart:179-187; M/box_media_send.dart:238-249
final class EchoDropped(String tempId, int conversationId, {required bool tempRowsOnly}); // M/box_pump.dart:380-387; M/actions.dart:51-56
final class MessageShown(MessageModel row, int? ownUserId, int? active);         // _addMessageToState, M/history.dart:128-148,171
// changes to a shown row
final class RowChanged(MessageModel updated);                                    // _showBoxRow, M/box_actions.dart:496-504
final class RowEdited(int messageId, MessageModel edited);                       // M/actions.dart:109-120
final class RowReverted(MessageModel original);                                  // M/actions.dart:131-153
final class CountdownsStarted(int conversationId, int? ownUserId, DateTime now); // M/box_store.dart:167-191
final class QuotesCleared(int conversationId, WireKey wire);                     // M/box_actions.dart:766-783
final class MessageRemoved(int messageId, int conversationId);                   // M/events.dart:115,134-145
final class ChatCleared(int conversationId);                                     // M/events.dart:27,37-38
final class ConversationsRemoved(Set<int> ids);                                  // M/events.dart:50-54
final class ExpiredPruned(DateTime now);                                         // M/actions.dart:187-204
// silent by rule (today's writes with no notify of their own)
final class MessageTombstoned(int messageId);                                    // M/events.dart:97
final class CacheSynced(int conversationId, {required bool onlyIfWarm});         // M/box_send.dart:486, M/box_store.dart:383-385
final class CacheSeeded(int conversationId, List<MessageModel> rows);            // seedCacheForTest, MP:701-703
final class UnsavedHeld(MessageModel row);  final class UnsavedReleased(int id); // M/box_store.dart:323,338; M/box_actions.dart:727
final class SessionReset(TimelineReset kind);
enum TimelineReset { freshConnect, signOut, historyWiped }

/// PURE. Each event kind has ONE fixed script that mirrors today's statement order.
sealed class Step {}
final class Mutate extends Step { final List<TimelineOp> Function(TimelineView) plan; }  // view in, ops out
final class Yield  extends Step {}        // the caller's non-timeline effects run here
final class Notify extends Step { final bool Function(Applied) when; }
List<Step> timelineScript(TimelineEvent e, QuoteEnricher quotes);

/// Diff vocabulary (the VectorDiff analogue). It encodes in-place vs reassign, so list identity is unchanged.
sealed class TimelineOp {} // RowsReassigned, RowAppended, RowSetAt, RowsRemovedAt, CacheSet, CacheRemoved, CacheRowSetAt,
                           // CacheRowsRemovedAt, CacheCleared, TombstoneAdded, TombstonesCleared, UnsavedSet,
                           // UnsavedRemoved, UnsavedCleared, OpenChatSet

abstract interface class QuoteEnricher {   // adapter wraps EncryptionProvider + enrichMessageReplyPreview (MP:750-755)
  MessageModel enrich(MessageModel row, Iterable<MessageModel> lookup);          // synchronous
}
abstract interface class TimelineView {    // synchronous reads, same answers as today
  List<MessageModel> get rows;             // the LIVE list (MP:692 semantics kept)
  int get openConversationId;
  bool isDeleted(int id);
  MessageModel? rowById(int id);   MessageModel? rowByTempId(String tempId);
  bool hasCache(int c);            List<MessageModel> cached(int c);  // unmodifiable copy, M/history.dart:21-22
  MessageModel? unsaved(int id);                                      // M/box.dart:127
  MessageModel? held(int c, bool Function(MessageModel) names);       // rows, unsaved, cache: M/box_actions.dart:464-468
}
final class Applied { final bool matched; final List<MessageModel> written; }

final class MessageTimeline implements TimelineView, Listenable {
  MessageTimeline({required QuoteEnricher quotes});
  /// The ONLY write. Synchronous, returns no Future. `yields[i]` runs at the i-th Yield of the script.
  /// No try/finally: a throw skips the remaining steps, as a throw skips the remaining statements today.
  Applied dispatch(TimelineEvent e, {List<void Function(Applied)> yields = const []});
  void reset(TimelineReset kind) => dispatch(SessionReset(kind));     // silent
  @override void addListener(VoidCallback l);  @override void removeListener(VoidCallback l);
}
```

Three rules do the work:
- **Notify is a rule of the event kind, not a state diff.** `EchoFailed` and `RowChanged` notify when no row matched, because today's sites do (`M/send.dart:1000-1005`, `M/box_actions.dart:497-504`). `MessageShown` notifies for a closed chat too (`M/history.dart:171`).
- **`Yield` exists because today's code runs other effects between the row write and the notification.** `_addMessageToState` updates the chat list, marks read and clears typing between `M/history.dart:148` and `:171`. The caller passes those statements per call, in its own stack frame.
- **The listener list is hand-written, not `ChangeNotifier`.** It calls listeners synchronously in registration order and lets exceptions propagate. `ChangeNotifier` catches listener exceptions (`change_notifier.dart:434-437`), and the fake at `chat_input_bar_attachment_test.dart:222-234` throws from `notifyListeners` so that the throw leaves `sendVideoMessage` (`M/send.dart:298-313`).

## 2. Usage

- **Facade:** `final timeline = MessageTimeline(quotes: _quotes)..addListener(notifyListeners);` and `get messages => timeline.rows;`. The facade is an ordinary subscriber; the module holds no reference to it.
- **`_quotes`** is a small standalone class with a settable `EncryptionProvider? encryption` field, set in `setEncryptionProvider` (`MP:911-912`). It is not a closure over the facade.
- **Notifications:** 33 of the 63 sites follow a write to the five fields and move into scripts (counted by enclosing member over the 27 files). The other 30 stay as facade `notifyListeners()`: typing, reply target (`MP:802-807`), calm holds, sibling line, profile, `MP:1114`, `MP:1178`, `MP:1199`, and the timer's trailing notify at `M/send.dart:1037`.
- **Flows** call `timeline.dispatch(...)` and the sync reads; they never index rows. `_retryNow` reads its row through `rowByTempId` (`M/send.dart:583-586`).
- **UI:** unchanged in phases 2 and 3. No code outside the library writes to the `messages` list (grep over `lib`), so the readers keep working on `timeline.rows`. A later behavioural PR can let `ChatDetailScreen` watch `timeline` alone.

```dart
test('a sent row replaces its echo: one notify each, cache synced after the second', () {
  final t = MessageTimeline(quotes: const _NoQuotes());
  final log = <String>[];
  t.dispatch(const ChatOpened(7));
  t.addListener(() => log.add('n rows=${t.rows.length} cache=${t.cached(7).length}'));
  t.dispatch(LocalEchoAdded(echo(tempId: 't1', conversationId: 7)), yields: [(_) => log.add('reply cleared')]);
  t.dispatch(MessageShown(sent(id: 900, tempId: 't1', conversationId: 7), 1, 7), yields: [(_) => log.add('preview')]);
  t.dispatch(const CacheSynced(7, onlyIfWarm: false));
  expect(log, ['reply cleared', 'n rows=1 cache=0', 'preview', 'n rows=1 cache=0']);
  expect(t.rows.single.id, 900);  expect(t.cached(7).single.id, 900);
});
```

### Walk 1: text send, success

| Today | New |
|---|---|
| `_messages.add(temp)`, reply target cleared, **N1** (`M/send.dart:65-69`) | `dispatch(LocalEchoAdded(temp), yields: [clear reply])`; script `[Mutate(append), Yield, Notify]` gives **N1** |
| Row read by `tempId` before the first await (`M/send.dart:803`) | `timeline.rowByTempId(tempId)`, sync |
| Record written, proven, kept copy dropped (`M/box_send.dart:465-474`) | Unchanged; the flow owns it |
| `_addMessageToState(sent)`: echo removed, row upserted (`M/history.dart:134-148`); chat list updated, typing cleared (`:150-170`); **N2** (`:171`) | `dispatch(MessageShown(sent, own, active), yields: [lines 150-170])`; script `[Mutate, Yield, Notify(always)]` gives **N2** |
| `_updateCache` if viewing and warm, after the notify (`M/box_send.dart:482-486`) | `dispatch(CacheSynced(c, onlyIfWarm: true))`, silent |

Two notifications, same positions, same order against the `ConversationsProvider` notify inside the yield. No `await` is added.

### Walk 2: inbound text, chat open, app visible, no timer

| Today | New |
|---|---|
| `_boxUnsaved[msg.id]` checked, then `recordExists` (`M/box.dart:127-140`) | `timeline.unsaved(id)`, sync; the rest unchanged |
| Stale check, persist, proof read, stale check (`M/box_store.dart:313-318`) | Unchanged; the flow owns it |
| `_boxUnsaved[id] = msg` if not proven (`:323`) | `dispatch(UnsavedHeld(msg))`, silent |
| `_showBoxMessage`: reveal chat, ping flag (`:366-373`) | Unchanged |
| `_addMessageToState`: upsert; chat list; `markConversationRead` calls `_startBoxCountdowns` (`M/actions.dart:26-31`), which finds no timer row and does not notify; typing cleared; **N1** (`M/history.dart:139-171`) | `dispatch(MessageShown(...), yields: [...])`. A nested `dispatch(CountdownsStarted)` runs inside the yield; its `Notify(when: written.isNotEmpty)` does not fire. Then **N1** |
| `_startBoxCountdowns` again, cache sync if warm (`M/box_store.dart:382-385`) | Nested dispatch again (silent), then `CacheSynced` |
| `_boxUnsaved.remove` (`:338`) | `dispatch(UnsavedReleased(id))`, silent |
| Later, the read mark: `_showBoxRow`, **N2** (`M/box_actions.dart:496-504`) | `dispatch(RowChanged(u), yields: [decryption cache, last-edited preview])`; script `[Mutate(rows, cache, unsaved), Yield, Mutate(re-enrich), Notify(always)]` gives **N2** |

With a disappearing timer the nested `CountdownsStarted` notifies inside the yield, before N1. That is today's order: `M/box_store.dart:191` fires before `M/history.dart:171`.

## 3. State it owns

Moves out of `messaging_provider.dart`: `_messages` (`MP:437`), `_openConversationId` (`MP:441`), `_conversationCache` (`MP:447`), `_deletedMessageIds` (`MP:451`), `_boxUnsaved` (`MP:477`).

| Reset | Effect | Today |
|---|---|---|
| `freshConnect` | rows reassigned to `[]`, tombstones and unsaved cleared; cache and open chat kept | `MP:1046-1047`, `:1081` |
| reconnect | nothing; no call is made | no line of `MP:1088-1112` names the five |
| `signOut` | rows, cache, tombstones, unsaved cleared; open chat NOT reset | `MP:1129-1131`, `:1147` |
| `historyWiped` | rows and cache cleared; tombstones kept | `MP:1193-1194` |
| `ChatClosed` | rows `[]`, open chat `-1`, notifies | `MP:1183-1185` |

Stays on the facade, with reasons:
- `_replyingToMessage`, `_editingMessage`, `_pendingEdits`, `_showPingEffect` (`M/send.dart:104`): composer and effect state, changed inside a yield.
- `_boxSessionEpoch` and the stale check: they guard the read flow, not the rows.
- Typing maps and every send guard.
- `clearBoxUnsent` on sign-out (`MP:1161-1164`): a persisted write that belongs to the outbound seam.

## 4. What it hides

- In-place versus reassigned list writes, and the aliasing of `messages`.
- The three-store fan-out of one row change (`M/box_actions.dart:497-500`).
- The filter and sort on open (`M/history.dart:105-111`) and the re-enrich pass.
- "Notify first, cache after" at `M/history.dart:113-114`, `M/events.dart:37-38`, `:134-145` and `M/box_send.dart:477-486`.
- The per-kind notify rule, including the two "always" kinds.
- The alias mutation of cache lists (`M/actions.dart:195`, `M/box_actions.dart:772-776`).

## 5. Migration

Precondition: the facade safety tests for notification count and order per flow (program §3.3). Today only three tests count notifications on this class, none on a message flow [notify.md §7].

1. **PR A1: tombstones.** `MessageTimeline` is born owning `_deletedMessageIds` (3 writes, 9 reads [map]). Events `MessageTombstoned` and `SessionReset`. Tests are the reset table; mutants "fresh connect keeps tombstones" and "history wipe clears tombstones". No existing test or fake changes.
2. **PR A2: unsaved map.** `_boxUnsaved` (8 writes, 7 reads [map]). Events `UnsavedHeld`, `UnsavedReleased`. Readers at `M/box.dart:127`, `M/box_relay.dart:276`, `M/box_sibling_read.dart:23` move to `unsaved(id)`. Mutant "fresh connect keeps unsaved".
3. **PR A3: rows, open chat and cache together.** They cannot be split: `_updateCache` derives the cache from the rows (`M/history.dart:40-51`).
   - Commit 1: the full event list; the adapter part file holds today's statements verbatim per event; the 53 write sites [map] call `dispatch`.
   - Commit 2: one script test per event kind plus the two walks, each red under a mutant: a dropped notify, `Yield` and `Notify` swapped, cache sync before notify, `RowsReassigned` in place of an in-place op.
   - Commit 3: the real module; the adapter is deleted.
   - The four fakes need no edit. `_ThrowingVideoMessaging` reads `loadedMessagesForTest` (`:227`), so that seam stays on the facade: it is a composer test.
4. **PR A4: callers move to the module.** `messageById` (`screens/chat_detail/scroll.dart:114`, 0 test uses) and `cachedMessagesFor` (`chat_detail_screen.dart:161`, `user_card_screen.dart:402`, `shared_media_section.dart:157`; 5 test uses in 3 files) become `messaging.timeline.*`. `hasCachedMessages` has no lib caller outside the library (15 test uses in 2 files). `seedMessagesForTest` (23 uses, 13 files), `seedCacheForTest` (14, 5) and `cacheMessageForTest` (1) become `timeline.dispatch` in tests. Every edited test needs the mutant ledger. `messages` stays on the facade.

**Decision for you:** A1 and A2 touch no public forwarder, so the forward count cannot fall in them. Either fold them into A3 as extra commits, or accept two PRs with a flat count.

## 6. Risks

- **Re-enrich seen one step early.** In `RowChanged` it must run after the yield (`M/box_actions.dart:501-503`). Test: a `ConversationsProvider` listener reads `messages[i].replyTo` during the yield and sees the old quote.
- **Two yields in one script.** `RowEdited` is `[Mutate, Yield(preview), Mutate(cache), Yield(cancelEditMessage, which notifies at MP:997-1000), Notify]` (`M/actions.dart:109-120`). A wrong index swaps the state the two notifications see. Test: the edit flow logs cache content at each notification.
- **Nested dispatch plans on stale state.** Each `Mutate` must plan from the state at its own step. Test: `MessageShown` with a timer row; the following `CacheSynced` holds the `expiresAt` set by the nested dispatch.
- **A throwing listener.** Steps after the notify are skipped, as today. Test: the existing UI-07 test (`chat_input_bar_attachment_test.dart:966`), plus a module test that a throw skips the next step and leaves no latch behind.
- **List identity.** `ChatDetailScreen._ownRows` hands the live list to the list view (`chat_detail_screen.dart:153-156`). Test: `identical(t.rows, before)` holds after every in-place event and fails after `ChatOpened`, `CacheShown`, `StoredRowsMerged`, `ChatClosed` and the resets.
- **Double delivery.** If a widget ever listens to both the facade and the timeline it runs twice per change. Test: the facade count tests; a test that only the facade subscribes during phases 2 and 3.
- **Wrong reset kind.** `signOut` must leave the open chat; `freshConnect` must leave the cache. Test: the reset table, one mutant per cell.
- **A dropped yield at one of the 33 sites.** The chat-list preview would update after the notify or not at all. Test: per-flow tests that log `ConversationsProvider` and `MessagingProvider` notifications into one list.
- **Deadlock or extra hop:** none introduced. `dispatch` takes no lock and returns no `Future`.

## 7. Trade-offs, and when not to choose this

- **Cost:** 26 event classes, 15 op classes and a step interpreter, to reproduce what is today 53 plain statements. The scripts copy today's accidental ordering, double notifies included, into typed form.
- **The yields are the weak point.** They are per-call continuations, not stored dependencies, but a strict reading of "a callback that reaches `MessagingProvider`" could reject them. The same question applies to the facade subscribing as a listener. Both need your ruling before PR A1.
- **Gain:** one write path, a pure core that is table-testable without any provider, and resets as data. It also gives a diff vocabulary a later PR can stream to the UI instead of 63 full rebuilds.
- **Do not choose it if** the program wants the smallest diff per PR, or if nobody plans to consume the diffs. Then the op layer is dead weight.
- **What I would prefer:** a plain store with about ten intention methods (`addEcho`, `show`, `replace`, `remove`, `open`, `close`, `reset`) that mutate without notifying, while the facade keeps every `notifyListeners()` where it is until the non-timeline state has left too. That needs fewer types and no continuation, and a reducer can be put behind those methods later.
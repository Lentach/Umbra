# PR 2.0-4 notes (notifications), worktree fireplace-msg-2.0-4 @ 9c33ab0b

Verified sites (paths under frontend/lib/providers/):
- send text optimistic: messaging/messaging_provider.send.dart:65-69 (`_messages.add(temp)` → notify; cache NOT written).
- own send settled: messaging/messaging_provider.box_send.dart:483 `_addMessageToState(sent)` (notify at history.dart:171) THEN warm-cache `_updateCache` :488-491.
- failure: send.dart:996-1006 `_markMessageFailed` (row → failed, notify, no cache write).
- video optimistic: send.dart:296-313; upload done box_media_send.dart:249.
- inbound: box_store.dart:361 `_showBoxMessage`: `_addMessageToState` (notify) then `_updateCache` if inView && warm (:382-384).
- _addMessageToState history.dart:128-172: adds only when conv == viewing; always notifies (other chat too).
- markConversationRead actions.dart:26 → `_sendBoxReadReceipt` box_receipts.dart:199: switch OFF by default
  (messaging_provider.dart:614 `receiptsAndTyping = () => false`) → `_markBoxRead` :273 → `_replaceBoxRow` → `_showBoxRow`
  box_actions.dart:496-505 (row write, cache patch, notify).
- receipt intake: box_receipts.dart:432 `_takeBoxSignal`, `rcpt d` always honoured; `_takeBoxReceipt` :470 → `_replaceBoxRow`.
- edit: actions.dart:74-123: row write, warm `_updateCache`, `cancelEditMessage()` (notifies only in edit mode), notify :120.
- delete for me: events.dart:96-146: row removed, notify :134, THEN cache update :136-145.
- delete for everyone: box_actions.dart:910 `_deleteOverBox` → `_sendBoxAction` → `_applyBoxDelete` → `_deleteMessageLocally`.
- open chat: history.dart:70 getMessages → `_installChat` :96-115 notify :113 THEN `_updateCache` :114; then
  async `_mergeLocalBoxRows` box_local_rows.dart:26-86 (notify :86 only if records hold rows not shown).
- setActiveConversationIdForTest (messaging_provider.dart:884) does not notify.

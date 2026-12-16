# Code review of PR #355 (baseline F1/F2), verbatim

Reviewer: Opus `reviewer` agent, read-only, on `93c525a8..fix/baseline-f1-f2` before the review fixes. Its line numbers are those of that pre-review branch.

**Status, 2026-12-16:** every must-fix and should-fix item below was fixed before the re-drive and the merge (`999be57d`):
- #1 warm cache: `_showPromoted`; mutant F104.
- #2 Retry race: one synchronous guard and claim; F105.
- #3 deleted row: `_userDeletedTempIds` is checked before and after the awaits.
- #4 position: the row is replaced in place.
- #5 stride-0 loop and #6 `ArgumentError`: `fragmented_mp4_duration.dart`.
- #7 test gaps: 4 receipts tests and 3 fMP4 tests.
- Nits: kept copies are read once per receipt; the sign-out order is fixed.
- Not changed: the link-preview difference (accepted, see the nit) and the `_getUint64` comment (the function was replaced by 32-bit halves).

---

I found one must-fix in F1: the `_conversationCache` copy of the chat still holds the red row after promotion. Six further issues are should-fix and four are nits. I only read code and ran no tests, builds or devices. Branch range reviewed: `93c525a8..fix/baseline-f1-f2`.

## Must-fix

**1. The chat's cached copy still holds the red row, so it comes back next to the delivered one.** P1, confidence 0.75. `messaging_provider.box_local_rows.dart:330-337`
- **Evidence:** `_promoteConfirmedUnsent` updates the in-RAM chat rows only, through `_addMessageToState`. It never touches `_conversationCache`. The normal send path does: `box_send.dart:483-492` updates the cache, and its comment says that without it a resume, which calls `loadCachedMessages`, shows a stale list.
- **How it shows up:** the cache gets the red row whenever `_installChat` runs while the row is on screen, for example on every resume (`chat_resume_reassert.dart` calls `loadCachedMessages` and then `getMessages`).
  - After the promotion, the next resume or reopen loads the cache with the red row. `_mergeLocalBoxRows` then adds the stored record because its id is not held. The red row's kept copy is gone, so nothing removes it.
  - The chat now shows a red "Ponów" row and the delivered row for the same message.
  - The same happens when the receipt lands while the chat is not open: `_addMessageToState` touches nothing of that chat, and its cache keeps the red row.
- **Worse:** tapping Ponów on that stale red row re-sends under the same wire id. The friend's device drops the repeat, but the box takes it, so `_sendOverBox` stores a second record with that wire id. `wireHolder` then returns null because two records claim it (`encryption_service.dart:5047-5050`). After a restart there are two bubbles, and receipts, edits, deletes and quotes for that wire stop resolving to a record.
- **Fix:** after the kept copy is dropped, replace the red row wherever it is shown:
  ```dart
  final cache = _conversationCache[conversationId];
  if (cache != null) {
    final i = cache.indexWhere((m) => m.tempId == tempId);
    if (i != -1) cache[i] = sent; else cache.removeWhere((m) => m.tempId == tempId);
  }
  final viewing = _effectiveActiveConversationId ?? _openConversationId;
  if (conversationId == viewing && _conversationCache.containsKey(conversationId)) {
    _updateCache(conversationId);
  }
  ```
- **Test gap:** add a test that runs the receipt with the chat on screen and a warm cache, then calls `loadCachedMessages` and `getMessages`, and expects exactly one row.

## Should-fix

**2. A retry already under way is not detected, so the message can end up stored twice.** P1, confidence 0.7. `box_local_rows.dart:306-313` and the awaits up to line 332.
- **Evidence:** the guard only checks `_boxInFlight`. A Ponów retry adds the message's tempId to `_boxInFlight` only inside `_sendOverBox`. Before that it awaits the link-preview fetch, `_keepBoxUnsent` (which re-saves the kept copy), `_friendQueueBusy` and `_boxRoute` (`send.dart:786-930`). During that time only `_emittedSendTempIds` holds the tempId. The send queue uses `_pumpOwned` the same way.
- **What goes wrong:** a receipt in that window promotes the message. The retry then also succeeds and stores a second record with the same wire id. Its `_addMessageToState` replaces the promoted row with a "sent" one, so the tick drops back from delivered to sent, and you get the same `wireHolder` breakage as in #1.
  - The guard is also checked only once, before three awaits, and never re-checked.
  - The trigger is likely in practice: the user taps Ponów just as the network returns, which is exactly when the held frame flushes and the receipt arrives.
- **Fix:** use the same exclusion set as `_claimWaiter`, and claim the row in one synchronous step after the match:
  ```dart
  if (match == null ||
      _boxInFlight.contains(match.key) ||
      _emittedSendTempIds.contains(match.key) ||
      _pumpOwned.contains(match.key) ||
      _userDeletedTempIds.contains(match.key) ||
      EncryptionService.boxUnsentWaits(match.value) ||
      own != _currentUserId) {
    return;
  }
  final tempId = match.key;
  _boxInFlight.add(tempId); // a Retry/pump now stands aside
  try { /* nextLocalId … _addMessageToState */ } finally { _boxInFlight.remove(tempId); }
  ```
  `_retryNow` and `_retrySendInPlace` refuse a row that is not `failed`. So the claim should also flip the row on screen to `sending`, as `_claimWaiter` does, and put it back to `failed` on the "not proven stored" exit.
- **Test gap:** no test covers this. A mutant that deletes the `_boxInFlight.contains(match.key)` line survives the new tests.

**3. A red row the user deleted can come back as delivered.** P2, confidence 0.6. `box_local_rows.dart:306-337`
- **Evidence:** `deleteMessage` (`actions.dart:41-56`) removes the row and fires `dropBoxUnsent` without waiting for it (`.ignore()`), recording the tempId in `_userDeletedTempIds`. Promotion never checks `_userDeletedTempIds`.
- **What goes wrong:** a receipt that reads the kept copy before the drop lands, or a delete during promotion's awaits, stores the message and `_addMessageToState` puts it back on screen.
- **Fix:** check `_userDeletedTempIds.contains(tempId)` in the first guard (#2) and again after the last await, before persisting or adding the row.

**4. The promoted row is appended at the bottom of the chat instead of its time position.** P2, confidence 0.6. `box_local_rows.dart:337`
- **Evidence:** `_addMessageToState` removes rows by tempId and then calls `_messages.add(msg)` with no sort (`history.dart:135-148`). The promoted row keeps the kept copy's old timestamp. The screen renders list order (`chat_detail_screen.dart:154`, no sort).
- **What goes wrong:** if anything newer is in the chat, such as the friend's replies during the outage or a later send, the promoted message jumps below them. After a reopen the sorted merge puts it back.
- **Fix:** replace the red row at its index, falling back to `..sort(_byTimeThenId)` when it is not on screen, instead of going through `_addMessageToState`'s append. Keep the `updateLastMessage` and `notifyListeners` calls.

**5. A crafted voice note can freeze Android playback.** P2, confidence 0.8. `frontend/lib/utils/fragmented_mp4_duration.dart:153-170`
- **Evidence:** when a `trun` names no per-sample fields (flags `0x000`), `stride` is 0. The bounds check `at + count * stride > trun.end` then passes for any `sample_count`, up to `0xFFFFFFFF`. The loop runs `count` times on the UI isolate from `NativeVoicePlayer.setAudioBytes` (tap to play). That is about 4.3 × 10⁹ iterations per 16-byte `trun`, and a multi-MB note can carry thousands of them.
- **Impact:** a malicious or compromised friend's voice note hangs the app until Android kills it, on every tap. The doc comment says "a voice note is never refused or broken here".
- **Fix:**
  ```dart
  if (at + count * stride > trun.end) return null;
  if (flags & 0x100 == 0) {
    time += count * fallback;
  } else {
    for (var i = 0; i < count; i++) {
      time += input.getUint32(at);
      at += stride;
    }
  }
  ```

**6. On the web, `on RangeError` does not catch an out-of-bounds read.** P3, confidence 0.85 on the mechanism. `fragmented_mp4_duration.dart:20-28`
- **Evidence:** dart2js compiles `ByteData.getUint32` straight to `DataView.getUint32` with no bounds check (`native_typed_data.dart:733-739` in the local SDK). The JS `RangeError` is turned into a Dart `ArgumentError` (`js_helper.dart:2067-2080`: "Translate to a Dart ArgumentError").
- **Impact:** at the web call site (`recording_controller.dart:646`), a recording that ends mid-field reaches the outer `catch` and shows `snackbarFailedToReadRecording`, so the note is lost instead of sent unpatched. Real Chrome output is unlikely to trigger this, but the comment's claim is false on the platform where the function runs.
- **Fix:** `} on Object { return bytes; }`, with the comment corrected (VM gives `RangeError`, dart2js gives `ArgumentError`). The other option is to bounds-check every read against the box end. That also stops writes landing outside a too-short `mvhd`/`tkhd`/`mdhd` box.

**7. The new tests miss bugs that are plausible.**
- `messaging_provider_box_receipts_test.dart:1335-1410` covers promotion, restart and waiting in line well. It does not cover the in-flight skip, a warm cache or resume (#1), a closed chat, or a `read` receipt (`tick: read` persisted).
- `fragmented_mp4_duration_test.dart` only builds version-1 `mvhd`/`tkhd`/`mdhd`/`tfdt`. If the v0 offsets (`tkhd` duration at body+20, timescale at body+12, 32-bit `tfdt`) were off by 4, no test would fail. Safari's recorder may write v0 boxes, though I did not check. Its "never a throw" case never reaches a read past the buffer end: the `cut` input fails at the top-level box parse first.
- Add one v0 recording case, and one case that is truncated inside the last box's fields.

## Nits

- **Performance** (`box_receipts.dart:487-489`): every wire id in a receipt that is not held here costs one `boxUnsent` call. That is a serialized `_reloadPrefsForCrossContext` plus a scan of all kept copies, so a `rcpt r` naming 50 expired disappearing messages does 50 reloads. Read the kept copies once per receipt and pass the map in.
- **Sign-out timing** (`box_local_rows.dart:333-334`): `_sendTokenByTempId` and `_boxTempIds` are written after `await enc.dropBoxUnsent` with no account re-check. A sign-out during that await leaves the old account's entries in the new session's maps. Move both lines under the `own != _currentUserId` check.
- **Link preview:** the promoted record has no link-preview url or title (the kept copy never stored them), while the friend's copy shows a preview card. This is acceptable, but it is a difference from a normal sent record.
- **Comment** (`fragmented_mp4_duration.dart:31-33`): `_getUint64` on the VM wraps for high words ≥ 2³¹. This is harmless because `size < header` rejects it, but the comment implies it is exact.

## Checked and fine
- **Forged or foreign receipts:** they are read only from the peer's own queue (`consumeBoxEntry`, refused on the request queue and self-queue), and `boxUnsent(own, conversationId)` is scoped to that peer's chat. The friend can only promote a message whose wire id it received.
- **Concurrent receipts:** `_runDecryptSerialized` per peer means two receipts for one wire cannot promote twice.
- **Dedup after a restart:** `_mergeLocalBoxRows`'s `sentWires` check removes a kept copy left behind by a crash between the store and the drop.
- **Disappearing messages:** the countdown starts from the kept `at`, which matches decision 41.
- **Media:** the sender's own copy and delete secret are kept at upload (`box_media_send.dart:224-229`), before the frames go out.
- **Copies to the sender's other devices:** they travel in the same socket batch as the frame to the friend. That nothing is resent to them is not provably a defect.
- **Box offsets:** `mvhd`/`mdhd` timescale is at body+12 (v0) and body+20 (v1). `tkhd` duration is at body+20 / body+28. `tfhd` optional fields (`0x01`=8, `0x02`=4, `0x08` default duration), `trun` (`0x01`/`0x04` skips, duration first in a 4-byte-per-flag stride), `tfdt` v0/v1 and `trex` body+12 are all correct.
- **Length and range:** the movie-timescale length is rounded up. Integers stay well below 2⁵³ for real notes. There are no 64-bit `ByteData` accessors.
- **Android `.m4a` and non-MP4 input:** an Android `.m4a` has no `mvex`, and WebM or empty input fails the `ftyp` or top-level parse, so both come back unchanged as the same object.

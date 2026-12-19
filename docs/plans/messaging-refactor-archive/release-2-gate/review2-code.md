# Round 2: code axis, synthesized design (`docs/plans/2026-12-19-messaging-refactor-release2-design.md`) vs `777188e7`

**Verdict: no blocker, no major.** The SigNarrow + indicator merge in §2 reproduces today's lines cell by cell. Every number checks out within the stated ±50. Four minors, each a one-line fix in the doc.

## §2 reset table, cell by cell (MP, opened)

**freshConnect: OK.**
- `1012` typing status; `1013-1016` typing timers; `1017` `_cancelBoxVoiceTimers` (both maps, `rcpt:353-359`); `1018` peer voice; `1035` owed cancel (`rcpt:98-103`); `1036` read-reported; `1038` typing-sent-at.
- `1037` `_boxSeenMarked` correctly stays.
- One call at `1012` crosses `1019-1034`, all synchronous. The two with a body: `_boxLists.reset` (`box_device_list_refresh.dart:79-85`, no callback) and `_frames.reset` (`frame_sender.dart`, clears the pause).

**reconnect: OK.** `1058-1064` = typing status, timers, both voice maps, peer voice. The owed batch, read-reported and throttle are kept, as today.

**disconnect: OK.**
- `1085-1089` = typing timers and both voice maps. The typing status and peer voice are kept (the quirk).
- The call must sit AFTER `1084` `_cancelDelayedRetryIfAny()`: mutant U06 (`scripts/messaging-mutants.mjs:444`) anchors on `void onDisconnect() {\n    _cancelDelayedRetryIfAny();\n`. "First moved line" = `1085` does that.

**signOut: OK.**
- `1095-1101` + `1130,1131,1133`. The lines crossed (`1102-1129`) are synchronous: `_clearPumpState` (`MP:292-302`) clears maps, `clearBoxUnsent(...).ignore()`, and `_boxLists.reset`.
- `_account.userId = null` (`1138`) stays after it.

**dispose: OK.** `1176` = the owed timer only. Typing timers and both voice maps go through `onDisconnect()` at `1175`, after `_account.dispose()` (`1169`). After dispose, no timer in the module can raise.

## §2 indicator merge

- **`_takeBoxSignal` staying is fine.** It calls `_showBoxTyping` synchronously before `return true` (`rcpt:458-459`). As `_signals.showTyping(...)`, the raise at `rcpt:546` → the shell's `notifyListeners` runs in the same stack. The two Timer raises (`rcpt:530,540`) fire from the module's own timers, as today.
- **`peerMessageArrived` is fine:** it is `history.dart:117-123` verbatim, and `history.dart:124` `notifyListeners()` stays after it. It must NOT raise; the design does not have it raise.
- **Notify count 64 → 61: correct.** The only notifies moved are `rcpt:530,540,546`. `_takeBoxSignal` and `peerMessageArrived` have none.
- **S −12** (the 8 of the brief plus `_boxVoiceTimers` `MP:634`, `_typingStatus` `:654`, `_typingTimers` `:655`, `_partnerRecordingVoice` `:656`) and **W −1: correct.** That gives 66 → 54 → 50 → 43.
- `isPartnerTyping` / `isPartnerRecordingVoice` stay by name. The only fake overriding them is `test/screens/chat_detail_header_status_test.dart:35,38`.
- **Kept forwards `_sendBoxTyping` / `_sendBoxRecordingVoice`:** `send.dart:533-546` stays byte-identical. E05's `find` (`mutants:663`) still matches, so no re-point is needed.
- **Mutant anchors affected by 2.2-1:** only N02/N03 (`mutants:268,274`, `history:123-124`). The design re-points them. N13/F101 stay (`_takeBoxReceipt` stays in the shell). Nothing anchors in `_showBoxTyping`, in the reset lines `1012-1038`, `1058-1064`, `1095-1101`, `1130-1133`, or in `pump:505-508`.

## Numbers

**ΔL 2.2-1 ≈ −380 holds.** The indicators recount against SigNarrow gives ≈ −86:
- `_showBoxTyping` `rcpt:516-547`: 32 lines;
- `_boxTypingShown` / `_boxVoiceShown` with their docs: 6;
- the `_cancelPeerVoiceTimers` remainder SigNarrow kept: ≈ 7;
- fields `MP:633-634` and `652-658`: 10;
- `history:117-123` 7 → 1: 6;
- reset consolidation against SigNarrow's split, −26: fresh −7, reconnect −7, disconnect −5, signOut −7;
- the listener in the initializer: +1.

So: −307 − 86 + 8 ≈ −385.

- **The L chain is right:** 11,040 → 10,700 → 10,455.
- **The stop line is right:** 10,745 − 245 = 10,500.
- **U03/U04/P01 re-points are right:** U03 `mutants:434` anchors `MP:1134-1135`, changed by 2.2-2; U04 `:438` and P01 `:510` anchor `MP:1049-1052`, changed by 2.2-3. 2.2-1 touches none of them.

## Minors

1. **`OwedReceiptStore.oweDelivered` returns `Future<void>`, yet its comment says "`provider?.`".** `provider?.oweBoxDelivered(...)` is `Future<void>?` and will not compile against that signature. Either the member returns `Future<void>?` (today: `unawaited(_encryptionProvider?.oweBoxDelivered(...))`, `rcpt:115`), or the module checks `isWired` first. Both keep today's no-op.
2. **§2 names no shell-test mutant for 2.2-1** (rule 7: one `clearAll` shell test per module). Add SigNarrow's G16, the signOut kind at the `clearAll` call swapped to `reconnect`, run through §5's pattern.
   - Through `clearAll` + `reconnect` + `refreshDeviceLists`, the real code sends the waiting `rcpt d` at once. `_boxOwedDue` was cleared, so the flush from `onReady` (`MP:384` → `rcpt:157`) sends it. The mutant holds it to its moment.
   - The indicator cells cannot tell signOut from reconnect (reconnect clears them too), so the owed and throttle cells carry this test.
3. **2.2-2 carries ActLadderOut's A07 (`peerOf` returns own) into commit 2.** In commit 2 the adapter still runs the old `_sendBoxAction`, which reads `_conversationsProvider` (`bact:177-184`), so `peerOf` has no caller yet. Either switch `_sendBoxAction` to `_chats.peerOf` in commit 1, or run A07 on commit 3 only.
4. **§3's "A04 needs a live sibling" is right.** The same applies to ActLadderOut L04: account 2 needs a chat with the peer, or `route` is null at `frame_sender.dart:151` and the mutant sends nothing too.

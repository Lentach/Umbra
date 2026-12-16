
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

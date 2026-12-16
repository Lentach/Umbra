# Keys and wire names — Umbra messaging (KeysWireMap)

Repo `C:\Users\olek2\Desktop\fireplace`, master, HEAD `20abf630`. Release baseline: tag `v0.2.120` = `e884a6c0` (`git rev-parse v0.2.120`; the task's `--grep 'release: 0.2.120'` finds nothing, the tag exists). Published APK 0.2.120; web 0.2.128 (baton `.cursor/session-summaries/NEXT.consumed.md`).
Row ids: `P` = persisted name, `W` = wire name, `B` = backend behaviour, `D` = delta since 0.2.120. Counts are in `## Summary`; commands in `## Commands used`.

## Summary

Numbers (each from `rg -c '^\| X[0-9]+ ' keys-wire.md`, see Commands): **34 persisted-name rows** (P), **71 wire-name rows** (W; ids run to W75 with W57–W60 unused; several rows group sibling events), **17 backend-behaviour rows** (B), **14 delta rows** (D). Account socket: 24 `@SubscribeMessage` handlers, 23 of them with a client emit literal (18 found by `tools/acct_events.py` plus 5 behind `_emit?.call('…')`, found by `rg`; `fetchProvisioningBlob` has none); 34 server-emitted event names, 33 with a client listener (`recoveryKeyEnrolled` has none). Envelope kinds `t`: 21 literals (`rg -c "static const String type" frontend/lib/utils/e2e_envelope.dart` = 21).

What matters most to someone splitting `MessagingProvider`:

1. **Most box state is not stored by the box/contacts code you are splitting.** Of the `e2e_<uid>_box*` rows, 8 are defined in `services/contacts/contact_store*.dart` (`boxreq/sib/lid/gone/ntf/alive/look/in`, P03–P10). Six more box rows (`boxlists`, `boxdel`, `boxseen`, `boxowed`, `boxact`, `boxunsent_`; P14–P19) and the message-record families (`decrypted_`, `decrypt_raw_v1_`, `pendsend_v1_`; P11–P13) are defined and written inside `EncryptionService`. A module that "owns" box persistence must reach into `encryption_service.dart` (a no-edit area).
2. **One namespace, one sweeper.** Every `e2e_<uid>_*` row is wiped by `EncryptionService.clearAllKeys` (account delete) and by `_wipeAccountNamespace` (fresh device life) — except `boxlid_v1` and `boxgone_v1`, which the fresh-start wipe deliberately keeps (`encryption_service.dart:2491-2494`). Renaming any key prefix silently exempts old rows from every wipe.
3. **`e2e_<u>_boxsync_v1` (P21) is the one `e2e_` row that bypasses the `ContentKv`, and on Android the content store takes it away.** `BoxCatchUp` reads/writes raw `SharedPreferences` (`box_catch_up.dart:357-358,371-373,385-386`; LSP: `markKey` has no other reference). On Android the ContentKv is `NativeContentStore` (`content_kv_opener_io.dart:39,94,112`), which at EVERY open seeds every `e2e_`-prefixed String/int key of the same prefs singleton into its residue set (`native_content_store.dart:256-272`, only `e2e_diag_persist_v1` is exempt `:263`), copies it to the DB and REMOVES the prefs copy (`_drainBatch` `:488-507`; when a DB copy exists the stale DB value wins, `:271`, and the prefs copy is still removed). `BoxCatchUp.load` then answers `(at: null)` (`box_catch_up.dart:359`) and `catchUpSince(lastOnline: null)` is "no absence" (`box_catch_up.dart:75-76`), so `catchUpTick` owes nothing (`messaging_provider.box_sync.dart:26-34`). By the code, an Android app that was cold-started sends no `sync_req` for the time it was closed. [INFERENCE] on timing only: the drain is unawaited and starts at store open, the first tick runs at box ready. Not driven. Web is unaffected (prefs IS the store there).
4. **The wire has NO envelope version field.** `v` exists only on box frames (`v:1`, `box-wire.ts`) and the first byte of `BoxFrame` (`box_frame.dart:69`). Message kinds are the string `t` inside the Signal plaintext; an unknown `t` is logged `BOX_UNKNOWN_TYPE` and FINISHED (message consumed and dropped) on both the friend path (`messaging_provider.box.dart:397-401`) and the sibling path (`messaging_provider.box_sibling_read.dart:238-243`). So adding a kind is safe for old clients that merely lose the message; renaming one makes old clients drop it.
5. **Account-socket events are fire-and-forget by name, not acks** (`emit('x')` → server `emit('xResult')`); the box socket is the opposite: every event carries one object with `v:1` and an ack (`box_client.dart:517-537`). `searchUsers` answers carry no correlation id and the server serialises answers per socket for that reason (`chat-search.service.ts:57,75`, since 0.2.122; the client-side pairing in `FriendsProvider` was not read here).
6. **Backend contract the client's reliability rests on** (table B): a `send` to an unknown/deleted/reaped sid is `{ok:true}` and the blob is dropped (`box.service.ts:245-254`, `box.gateway.ts:149`), except `quota_exceeded` when the whole box is over the global message ceiling; normal queue full → `queue_full` at 128; request queue 50 → oldest dropped; 16 unacked per socket; messages 30–31 d; reaper every 10 min.
7. **Delta since 0.2.120 is small and wire-compatible.** No client wire name was added, removed or renamed in the scoped paths. Changes: three backend migrations (0034/0035/0036, server-only), SW 6→8 (new IndexedDB key `notifier-code`, Apple silent card), `boxntf_v1` gained optional `refused`/`noCode` keys (still `v:1`), new prefs key `contact_backup_due_<uid>`, `searchUsers` throttle 100→600. A 0.2.120 client interoperates with HEAD by the code (table D).
8. **Backend rollback hazard:** `box_notifiers.verifiedAt` is dropped (migration 0036); backend ≤ 0.2.127 INSERTs it. Roll back only after the hand-run down script (comment `backend/migrations/0036_box_notifiers_drop_verified_at.sql:9-11`; script `backend/migrations/down/0036_box_notifiers_drop_verified_at.down.sql`).
9. **Web and Android share names but not stores:** web = `localStorage` (`flutter.` prefix, `content_kv.dart:113`) with a sealed-family regex of 17 families (`sealed_web_content_kv.dart:97`); Android = SQLCipher DB `fp_content.db`, table `content_records(k, kid, v, vi)`, schema version 1 (`content_db.dart:17-30,49,121`), field-sealing only 4 families (`native_content_store.dart:126-131`).
10. **Surprise:** the SW still contains old-path push branches (`identity_changed`, `identity_reset_pending`, `identity_reset_cancelled`, `recovery_key_enrolled`, and the per-chat `conversationId/unreadCount/unreadTotal` card) that no backend source emits any more (`rg` of `backend/src` finds none). They are CLIENT-ONLY now (W74).


## A. Persisted names

Legend. `<u>` = account user id. "Per-account" = key contains `e2e_<u>_`. "Web" = `localStorage` key `flutter.<key>` through `SealedWebContentKv` (sealed families listed at `sealed_web_content_kv.dart:97`) else plain prefs; "Native" = row `k=<key>` in `content_records` of `fp_content.db` (SQLCipher) through `NativeContentStore` (field-sealed only when `isSealedKey`, `native_content_store.dart:126-131`: `_decrypted_`, `_decrypt_raw_v1_`, `_pendsend_v1_`, `_boxunsent_v1_`). ContentKv seam: `content_kv.dart` (abstract), opened by `EncryptionService._sharedPrefs` (`encryption_service.dart:248-260`). "clearAll" = `EncryptionService.clearAllKeys` (`encryption_service.dart:6825-6890`: deletes every `e2e_<u>_`-prefixed key from secure storage AND from the ContentKv; called by account delete, `encryption_provider.dart:4554`). "wipe" = fresh device life `_wipeAccountNamespace` (`encryption_service.dart:2487-2525`: same sweep, keeps `boxlid_v1`, `boxgone_v1`). "logout" = `disconnect(isLogout:true)` (`connection_provider.lifecycle.dart:161-172`) → `_releaseAccountState` (`connection_provider.box.dart:157-168`): clears provider RAM, `BoxPushNids.clear()` (`:164`), `MessagingProvider.clearAll` (`:160`, which calls `clearBoxUnsent`, `messaging_provider.dart:1128,1163`), closes the store; it deletes no `contact_v1_`/`box*` row except P19. On web the logout dialog can opt into the whole-origin erase (`settings_screen.dart:422-431` → `DeviceLocalDataEraser.eraseEverything`, `local_data_eraser.dart:70-110`; offered only when `kIsWeb`, `settings_screen.dart:43`). "eraser" below = that method (also the forgotten-passcode path, `passcode_gate.dart:115`).

### A1. ContactStore rows (`frontend/lib/services/contacts/`)

| id | literal | defined | readers / writers | value format | scope · backing | cleared by | migration / legacy |
|---|---|---|---|---|---|---|---|
| P01 | `e2e_<u>_contact_v1_<peerUserId>` | `contact_store.dart:81-83` | read all: `contact_store.dart:263`; write: `:516-538`, delete `:572`; backup restore applies via store | JSON `ContactRecord` `{v:1,userId,username,tag,avatar?,state,devices?,outbound?,settings,queues?,legacy,box?,ra?}` (`contact_record.dart:762-776`); `v>1` = unsupported-undetermined (`contact_store.dart:876-890`, `contact_record.dart:684`) | per-account · web sealed family `contact_v1_`; native plain row in SQLCipher | clearAll, wipe, eraser; NOT logout | none; `legacy{conversationId,requestId}` keeps pre-box ids (`contact_record.dart:595-640`) |
| P02 | `e2e_<u>_contact_v1_self` | `contact_store.dart:84` | `contact_store.dart:591-646` | JSON `{id,username,tag,avatar?,avPending?}` (`contact_store.dart:895-922`) | same as P01 | same as P01 | none |
| P03 | `e2e_<u>_boxreq_v1` | `contact_store.dart:94` (`requestQueueVersion=1` :95) | `contact_store.dart:267,685-716` | JSON `{v:1,queue:{rid,sid,nid,authPriv,sealPriv,sealPub,…}}` (`contact_store.dart:693-694`); `v>1` → `unsupported` (`contact_store.dart:853-870`) | per-account · web sealed family `boxreq_v1` | clearAll, wipe | none; deliberately outside `contact_v1_` (`contact_store.dart:86-93`) |
| P04 | `e2e_<u>_boxsib_v1` | `contact_store.dart:100`; `_siblingsVersion=1` `contact_store_siblings.dart:3` | `_siblingRow` `contact_store.dart:143-150`; codec `contact_store_siblings.dart:142-185` | JSON `{v:1,self?:ContactQueue,retiring?:[ContactQueue+since],siblings:[{deviceId,sid?,sealPub?,ackedSelfSid?}]}` | per-account · web sealed `boxsib_v1` | clearAll, wipe; no backup carries it (`contact_store.dart:98-99`) | none |
| P05 | `e2e_<u>_boxlid_v1` | `contact_store.dart:107` | `contact_store_inbox.dart:231-241,304-307`; wipe keep-set `encryption_service.dart:2491-2494` | plain decimal string = next local message id (`kFirstLocalMessageId = 2^48`, `message_ids.dart:6`) | per-account · NOT a sealed family (plain on web too) | clearAll only; wipe KEEPS it (issue #208) | none; never lowered |
| P06 | `e2e_<u>_boxgone_v1` | `contact_store.dart:112` | `contact_store_owed_deletes.dart:23,53-68` | JSON `{v:1,q:[{rid,key}]}` (`:62-66`, decode `:79`) | per-account · web sealed `boxgone_v1` | clearAll only; wipe KEEPS it | none |
| P07 | `e2e_<u>_boxntf_v1` | `contact_store.dart:117` (`notifiersVersion=1` :118) | codec `contact_store_notifiers.dart:20-80`; used by `box_notifiers.dart` | JSON `{v:1,target,nids:[...],refused?:{nid:ms},noCode?:{target,n,at}}` | per-account · web sealed `boxntf_v1` | clearAll, wipe | `refused`/`noCode` added after 0.2.120 (D07) |
| P08 | `e2e_<u>_boxalive_v1` | `contact_store.dart:123` (`siblingAliveVersion=1` :124) | `contact_store_alive.dart:23-87`, `box_sibling_alive.dart` | JSON `{v:1,d:{"<deviceId>":{h?,s?,k?,r?}}}` ms; `r:1` | per-account · web sealed `boxalive_v1` | clearAll, wipe | none |
| P09 | `e2e_<u>_boxlook_v1` | `contact_store.dart:131` (`friendLookupVersion=1` :132) | `contact_store_lookups.dart:5-45` | JSON `{v:1,f:{"<friendId>":ms}}` | per-account · web sealed `boxlook_v1` | clearAll, wipe | none |
| P10 | `e2e_<u>_boxin_v1_<rid>.<id>` | `contact_store_inbox.dart:3-6` (`_inboxVersion=1` :8) | write `contact_store_inbox.dart:230-256,367-379`; read `:182`; `BoxInbox` | JSON `{v:1,rid,id,lid,peer,dev,sig?,at,acked,self?,req?,list?,claim?,held?}` (`:99-115`); decode requires `lid>=2^48` (`:150`) | per-account · web sealed prefix `boxin_v1_` | clearAll, wipe; a row is deleted once it is BOTH consumed (`sig` dropped, `markInboxConsumed` `:319-320`) and `acked` (`_rewriteInbox` `:376-378`); else rewritten in place (`:379`); `pruneInbox` deletes consumed-but-unacked rows after 30 d (`:341-350`) | none; redelivery window 30 d (`kBoxRedeliveryWindow` `:12`), unread cap 128/queue (`:20`) |

### A2. Rows defined in `EncryptionService` but written by messaging/box code

| id | literal | defined | readers / writers | value format | scope · backing | cleared by | migration |
|---|---|---|---|---|---|---|---|
| P11 | `e2e_<u>_decrypted_<messageId>` | `encryption_service.dart:6943-6946` (`_decryptedContentPrefix`/`Key`) | writer `saveDecryptedContent` `encryption_service.dart:4341`; messaging builds payload `messaging_provider.decrypt.dart:262-305`, `messaging_provider.box_store.dart` | JSON record: payload `{content,senderId,wh?,sf?,replyTo?,reactions?,ttlFrom,tick,editedAt?,messageType?,mediaUrl?,mediaDuration?,mediaKey?,mediaIv?,mediaWidth?,mediaHeight?,…}` + stamps `_cid,_savedAt,_createdAt,_expiresAt,_disappearAfter,_wid,_wsid` (`plaintext_record_codec.dart:93-107,126`); sealed shape `{v:1,kid,iv,ct,…meta}` (`:86-89`) | per-account · web sealed; native field-sealed (`kid`,`v` blob) | clearAll, wipe, `clearDecryptedContentCache` (`encryption_service.dart:4724`) | pre-seal plaintext rows drained (`native_content_store.dart:252-290`, `sealed_web_content_kv.dart` drain) |
| P12 | `e2e_<u>_decrypt_raw_v1_<messageId>` | `encryption_service.dart:6948-6952` | `removeRawReplay` `:6958`; `_pruneRawDecryptedContent` keeps 40 per range (`:6950`) | raw ciphertext replay row for a not-yet-stored decrypt | per-account · sealed (both) | clearAll, wipe, `clearDecryptedContentCache` `:4725` | none |
| P13 | `e2e_<u>_pendsend_v1_<ct\|token>` | `encryption_service.dart:6776-6779` | NO writer at HEAD ("Nothing writes or reads them any more", `encryption_service.dart:6765-6772`); only pruned after 72 h (`prunePendingSendRecords` `:6784-6800`) | JSON with `at` stamp; outgoing plaintext of an older build | per-account · sealed (both) | `clearDecryptedContentCache` `:4726`; clearAll | "An older build wrote them" (`:4676-4678`) |
| P14 | `e2e_<u>_boxlists_v1` | `encryption_service.dart:1914` | write `:1950-1975`, load `:1978-2010` | JSON `{u:{"<peerId>":authorizationRecord\|null},r?:ms,a?:{v,live:[ids]}}` | per-account · web sealed `boxlists_v1` | clearAll, wipe; no backup | none |
| P15 | `e2e_<u>_boxdel_v1` | `encryption_service.dart:5206` (cap 5000 `:5203`, life 30 d `:5204`) | write `:5303`, read `:5341` | JSON map `"<senderId>:<wireId>"→ms` (negative = local-delete tombstone) | per-account · web sealed | clearAll, wipe; no backup | none |
| P16 | `e2e_<u>_boxseen_v1` | `encryption_service.dart:5371` (cap 5000 `:5369`) | read `:5440`, write `:5470` | JSON `{b:ms\|null,c:{"<chatId>":ms}}` | per-account · web sealed | clearAll, wipe | none |
| P17 | `e2e_<u>_boxowed_v1` | `encryption_service.dart:5492` (cap 5000 `:5490`) | read `:5586`, write `:5625` | JSON `{"<peerId>":{"<wireId>":sinceMs}}`, rows older than 30 d dropped on read (`:5597`) | per-account · web sealed | `clearDecryptedContentCache` `:4733`, clearAll, wipe | none |
| P18 | `e2e_<u>_boxact_v1` | `encryption_service.dart:5646` (cap 5000 `:5644`) | write `:5681-5752`, read `:5786` | JSON `{"<chat>+<s:w>":[{…action,_received}]}` | per-account · web sealed | `clearDecryptedContentCache` `:4731`, clearAll, wipe | none |
| P19 | `e2e_<u>_boxunsent_v1_<tempId>` | `encryption_service.dart:5835` (cap 200 `:5831`) | write `saveBoxUnsent` `:5838-5870`; `clearBoxUnsent` `:5992`, called from `MessagingProvider.clearAll` `messaging_provider.dart:1163` | JSON entry (its words) | per-account · sealed on both (`native_content_store.dart:131`, `sealed_web_content_kv.dart:97`) | **logout and fresh device life** (`MessagingProvider.clearAll` `messaging_provider.dart:1128,1163`, called by `_releaseAccountState` `connection_provider.box.dart:160`), clearAll, wipe, `clearDecryptedContentCache` `:4727` | none |
| P20 | `e2e_<u>_retired_v1`, `e2e_<u>_ledger_v1` | `encryption_service.dart:6073,6156` | read by ContactStore to floor the local-id counter `contact_store_inbox.dart:398-420` | id sets | per-account · plain | clearAll, wipe | none |

### A3. Raw SharedPreferences and device-global rows (outside `e2e_<u>_` ContentKv)

| id | literal | defined | readers / writers | value format | scope · backing | cleared by | migration |
|---|---|---|---|---|---|---|---|
| P21 | `e2e_<u>_boxsync_v1` | `box_catch_up.dart:354` | `BoxCatchUp.load/save/forget` `box_catch_up.dart:356-387`; `forget` called `connection_provider.dart:876` | JSON `{at?,owed?}` ms | per-account · RAW `SharedPreferences` (web `flutter.…` localStorage, plain: not in the sealed-family regex `sealed_web_content_kv.dart:97`; Android prefs XML); NOT via ContentKv | `BoxCatchUp.forget` (fresh device life only, `connection_provider.dart:876`); eraser `prefs.clear()` (`local_data_eraser.dart:75`); `clearAllKeys` removes it only when the ContentKv lists the key (`encryption_service.dart:6857-6862`): always on web (`sealed_web_content_kv.dart:521`), on Android only a copy the store seeded at open (`native_content_store.dart:367,412-419`) — a mark first written in this process is not listed [INFERENCE] | Android: the content store's legacy drain moves the row into `fp_content.db` and removes the prefs copy at every open (`native_content_store.dart:256-272,488-507`), where `BoxCatchUp` never reads it (Summary 3) |
| P22 | `contact_backup_due_<u>` | `contact_backup_service.dart:112` | write `:526`, remove `:117,573`, read `:582` | int ms epoch (owed jittered upload) | per-account · raw prefs | `ContactBackupService.forgetAccount` from `_forgetAccountFiles` (`encryption_provider.dart:4585`); eraser | new after 0.2.120 (D09) |
| P23 | `wake_all_muted_v1` | `wake_up_mute.dart:45` | `writeWakeUpMute` `:49-56`, `readWakeUpMuteFresh` `:60-64`; `conversations_provider.dart` imports it (`:18`); Android FCM isolate reads `android_fcm_local_notifications.dart:86-91` | string `'forever'` or ISO-8601 UTC | device-global · raw prefs | eraser `prefs.clear()` | none |
| P24 | `wake_check_v1` | `android_fcm_local_notifications.dart:98` | `:100-112` | JSON `WakeCheckState` | device-global · raw prefs | eraser | none |
| P25 | `e2e_diag_persist_v1` | `e2e_persistent_diag.dart:27` | used by messaging/connection via `E2ePersistentDiag.record` | StringList ring | device-global · raw prefs (deliberately left out of the content-store drain, `native_content_store.dart:262`) | `E2ePersistentDiag.clear` (`encryption_provider.dart:4591`, eraser) | none |
| P26 | `receipts_and_typing` | `settings_provider.dart:224` | read by messaging (privacy switch); owner `SettingsProvider` | bool | device-global · raw prefs | eraser | none |

### A4. Files, databases and IndexedDB

| id | literal | defined | readers / writers | value format | scope · backing | cleared by | migration |
|---|---|---|---|---|---|---|---|
| P27 | native file `fp_content.db` (tables `content_records(k TEXT PK, kid TEXT?, v BLOB?, vi INT?)`, `content_meta_rows(k, v)`; index `idx_content_records_kid WHERE kid IS NOT NULL`; meta keys `active_kid`,`shred_gen`,`shred_done_gen`) | `content_db.dart:17-41,49,56,121`; `native_content_store.dart:114-116` | `NativeContentStore`; opener `content_kv_opener_io.dart` | `schemaVersion = 1` (`content_db.dart:49`); `onCreate` only, no `onUpgrade` (`:51-60`) | device-global file (rows per account) in `getApplicationSupportDirectory` (`:119-121`) | `deleteLocalMessageStoreFiles` (Android only: `local_data_files_io.dart:18-24`) via eraser | legacy prefs→DB seed/drain `native_content_store.dart:252-290,462-500` |
| P28 | native dir `<appSupport>/box_media/<u>/<mediaId>` (+ `<mediaId>.del`, `.<n>.tmp` aside) | `box_media_store_io.dart:38-41,50,81,98,105` | `IoBoxMediaStore` put/get/delete/`deleteAccount` | raw UNFRAMED AES-GCM ciphertext; `.del` = 32-byte delete secret in the clear | per-account · native only | `deleteAccount` `:112-118` (account delete, `encryption_provider.dart:4578`); `deleteAllBoxMediaCopies` `:13-25` (eraser); NOT logout | none |
| P29 | web IndexedDB `umbra-box-media` v1, store `media`, key `<u>:<mediaId>` (+ `<u>:<mediaId>.del`) | `box_media_store_web.dart:10-11,26-27,61,70-76,133-138` | `WebBoxMediaStore` | same bytes as P28 | per-account · web only | `deleteAccount` `:85-91` (key range `<u>:`…`<u>;`); eraser's `wipeOriginStorage` (`local_data_eraser.dart:103`); NOT logout | none |
| P30 | web IndexedDB `fireplace-push` v1, store `kv`, key `box-nids` = `{nid:chatId}` | `box_push_nids_web.dart:10-13,25-26`; SW `web-push-sw.js:33-34,155` | page writes (`BoxPushNids.sync` `box_push_nids.dart:64-76`), SW reads (`web-push-sw.js:496`) | JSON `{"<nid b64url>": <local chat id>}` | device-global · web only | `BoxPushNids.clear()` at logout/switch (`connection_provider.dart:522`, `connection_provider.box.dart:164`; `clearBoxPushNids` deletes `box-nids` and `box-wake`, `box_push_nids_web.dart:34-47`) | none |
| P31 | same DB/store, key `box-wake` = `{base,waiting:{nid:count}}` | `box_push_nids_web.dart:13`; SW `web-push-sw.js:156` | SW only writer (`kvUpdate` `web-push-sw.js:562-582`) | JSON | device-global · web only | `clearBoxPushNids`, SW `applyPageTotal` | none |
| P32 | same DB/store, key `notifier-code` = `{code,at,endpoint,clients,visible}` | `box_push_nids_web.dart:14,50-89`; SW `web-push-sw.js:358-372` | SW writes, page `takeKeptNotifierCode` reads+deletes | JSON (see left) | device-global · web only | consumed on read; no sweep | NEW since 0.2.120 (D04) |
| P33 | same DB/store, key `pending-deep-link` = `{conversationId,at}`; key `wake-session` = `{refresh,api,liveAt?,attemptAt?,revokedAt?}` | `web-push-sw.js:33-35,552`; page `pending_deep_link_web.dart:16`, `wake_session_web.dart:11` | outside the scoped libs; listed because they share the DB | JSON | device-global · web | page drains / SW forgets | none |
| P34 | cross-context lock names `fireplace-contacts-<u>`, `fireplace-e2e-content-keys` | `contact_store.dart:85`; `sealed_web_content_kv.dart:55` | Web Locks, not stored data | — | web | — | — |

## B. Wire names

Direction: C→S client emits / S→C server emits. "Ack" = the socket.io ack answer; account-socket events have none (reply = a named event).

### B1. Box socket (`/box` namespace, no handshake auth): `box_client.dart` ↔ `backend/src/box/box.gateway.ts`

Namespace: client `box_client.dart:358` (`'$_baseUrl/box'`), server `box.gateway.ts:58`. Every client frame is ONE object with `v:1`; strict keys else `invalid_payload` (parsers `box-wire.ts:127-190`). Ack = `{ok:true,…}` or `{ok:false,code,retryAfterMs?}`; codes `invalid_payload,auth_failed,queue_full,quota_exceeded,limit,rate_limited,internal` (`box-wire.ts:31-39`; client enum `box_wire.dart:76`); client turns an unanswered/mismatched ack into `BoxUnknown` (`box_client.dart:517-537`), default call timeout 15 s (`:193`).

| id | event | dir | client | backend | request payload (defined) | ack |
|---|---|---|---|---|---|---|
| W01 | `createQueue` | C→S | `box_client.dart:552` | `box.gateway.ts:91` (parse `box-wire.ts:127`) | `{v,kind:'normal'\|'request',authPub,sig}` | `{ok,rid,sid,nid}` (`box.gateway.ts:107-112`); idempotent per `authPub` (`box.service.ts:205-211`) |
| W02 | `send` | C→S | `box_client.dart:597` | `box.gateway.ts:129` (parse `box-wire.ts:135`) | `{v,sid,blob(16384 B),mode?:'live'\|'quiet'}` | `{ok:true}` \| `queue_full` \| `quota_exceeded` (`box.gateway.ts:140-149`) |
| W03 | `subscribe` | C→S | `box_client.dart:643` | `box.gateway.ts:163` (parse `box-wire.ts:150`) | `{v,subs:[{rid,sig}] 1..256}` | `{ok:true,refused:[{rid,code:'auth_failed'\|'limit'}]}` (`box.gateway.ts:175-197`) |
| W04 | `ack` | C→S | `box_client.dart:714` | `box.gateway.ts:200` (parse `box-wire.ts:166`) | `{v,rid,id,sig}` | `{ok:true}` (acking a gone id is ok, `box.gateway.ts:217`) |
| W05 | `deleteQueue` | C→S | `box_client.dart:735` | `box.gateway.ts:229` (parse `box-wire.ts:175`) | `{v,rid,sig}` | `{ok:true}`; unknown rid / bad sig = `auth_failed`, which the client treats as success (`box_client.dart:747`) |
| W06 | `registerNotifier` | C→S | `box_client.dart:762,794` | `box.gateway.ts:255` (parse `box-wire.ts:183`) | step1 `{v,platform:'fcm'\|'webpush',token≤4096}`; step2 `{v,code,queues:[{nid,sig}] 1..256}` | step1 `{ok,state:'challenged'}`; step2 `{ok,refused:[{nid,code:'auth_failed'}]}` (`box.gateway.ts:265-289`) |
| W07 | `msg` | S→C | `box_client.dart:126` (listener) | `box-delivery.service.ts:194` | `{rid,id,blob}` (b64url) one per frame, ≤16 unacked per socket | none (client must `ack`) |
| W08 | `ping`, `packet` | engine.io | `box_client.dart:91-92` (liveness only) | socket.io library | — | — |
| W09 | HTTP `POST /box/media` | C→S | `box_client.dart:873-876` | `box-media.controller.ts:96` | headers `Box-Sid` (`box_client.dart:875`), `Content-Length` = one ladder rung, `Box-Delete-Hash` (`:876`) | `201 {id,bucket,expiresAt}` (`:106-119`); `413 bad_size`; `429 quota_exceeded`/`rate_limited` |
| W10 | HTTP `GET /box/media/:id` | C→S | `box_client.dart:914` | `box-media.controller.ts:174` | — | bytes, `Cache-Control: no-store`, or 404 |
| W11 | HTTP `DELETE /box/media/:id` | C→S | `box_client.dart:937-938` | `box-media.controller.ts:197-198` | header `Box-Delete-Secret` | `204` or uniform `404` |

CLIENT-ONLY engine events: W08. SERVER-ONLY: none (every gateway event has a client caller).

### B2. Account socket (`/`): `socket_service.dart`, ConnectionProvider ↔ `backend/src/chat/chat.gateway.ts`

Connect: `socket_service.dart:25-31` (`setAuth({token})`, `enableForceNew`, `disableAutoConnect`). No acks: server answers with a named event. Payload shapes: backend `backend/src/chat/dto/*.ts` (`chat.dto.ts`, `device-list.dto.ts`, `fetch-pre-key-bundle.dto.ts`, `identity-reset.dto.ts`, `provisioning.dto.ts`, `request-session-rebuild.dto.ts`, `upload-key-bundle.dto.ts`, `upload-one-time-pre-keys.dto.ts`). Generated by `tools/acct_events.py` (regex scan, not LSP); client emit sites outside ConnectionProvider are listed because they share the socket.

Client emits (C→S) vs backend `@SubscribeMessage`:

| id | event | client (first site) | backend | reply event |
|---|---|---|---|---|
| W12 | `searchUsers` | `friends_provider.dart:383` (+3), `socket_service.dart:55` | `chat.gateway.ts:530` (throttle 600/15 min, `:526-529`) | `searchUsersResult` |
| W13 | `setRequestQueue` | `box_session_queues.dart:98` | `chat.gateway.ts:545` (30/15 min) | `requestQueueSet` |
| W14 | `getOwnRequestQueues` | `box_sibling_swap.dart:131` | `chat.gateway.ts:561` (30/15 min) | `ownRequestQueues` |
| W15 | `getDeviceList` | `link_ceremony_controller.devices.dart:7` | `chat.gateway.ts:399` | `deviceList` |
| W16 | `getServerTime` | `socket_service.dart:68` (+1) | `chat.gateway.ts:228` (60/15 min) | `serverTime` |
| W17 | `uploadKeyBundle` | `socket_service.dart:74` (+1) | `chat.gateway.ts:235` | `keyBundleUploaded` |
| W18 | `uploadOneTimePreKeys` | `socket_service.dart:78` (+1) | `chat.gateway.ts:249` | `oneTimePreKeysUploaded` |
| W19 | `fetchPreKeyBundle` | `encryption_provider.dart:733,4520` | `chat.gateway.ts:258` | `preKeyBundleResponse` |
| W20 | `checkOwnKeyBundle` | `encryption_provider.dart:3996` | `chat.gateway.ts:271` | `ownKeyBundleStatus` |
| W21 | `getRegistrationLockNonce` | `encryption_provider.dart:3071` | `chat.gateway.ts:282` | `registrationLockNonce` |
| W22 | `requestSessionRebuild` | `messaging_provider.decrypt.dart:388,407`; `encryption_provider.dart:3215` | `chat.gateway.ts:348` | `sessionRebuildNeeded` to the peer |
| W23 | `enrollDeviceAuthority` | `socket_service.dart:84` (+2) | `chat.gateway.ts:369` | `deviceAuthorityEnrolled` |
| W24 | `updateDeviceList` | `link_ceremony_controller.devices.dart:401` | `chat.gateway.ts:384` | `deviceListUpdated` |
| W25 | `revokeDevice` | `link_ceremony_controller.devices.dart:319` | `chat.gateway.ts:414` | `deviceRevocationCompleted`, `deviceRevoked` |
| W26 | `openProvisioning`, `provisioningHello`, `provisionDevice`, `provisioningComplete`, `cancelProvisioning` | `link_ceremony_controller*.dart` (`:269,102,187,70,27`) | `chat.gateway.ts:436,447,462,491,509` | `provisioningOpened/HelloAck/Hello/DeviceAck/Blob/Completed/Cancelled` |
| W27 | `getIdentityBackup`, `setRecoveryKey`, `resetIdentityRequest`, `resetIdentityCancel` | `encryption_provider.dart:3046,3436,3393,3416` | `chat.gateway.ts:341,322,294,312` | `identityBackup`, `recoveryKeySet`, `identityResetStatus`, `identityResetCancelResult` |
| W28 | `fetchProvisioningBlob` | SERVER-ONLY (no literal in `frontend/lib`) | `chat.gateway.ts:477` | `provisioningBlob` |

Client listeners (S→C) from `connection_provider.events.dart` (`:41-207`) and `connection_provider.dart:743`:

| id | event | client | backend emitter (first) | notes |
|---|---|---|---|---|
| W29 | `socketReady` | `connection_provider.dart:743` | `chat.gateway.ts:182` | payload carries `serverTime`, `deviceId` (`connection_provider.dart:745-760`) |
| W30 | `serverTime` | `connection_provider.events.dart:200` | `chat.gateway.ts:230` | `{serverTime: ISO}` |
| W31 | `requestQueueSet`, `ownRequestQueues` | `connection_provider.events.dart:202,204` | `chat-search.service.ts:242,286` | answers include the throttle refusal (`chat.gateway.ts:541-544`) |
| W32 | `searchUsersResult` | `connection_provider.events.dart:196` | `chat-search.service.ts:102` | no correlation id; ordered per socket (`searchTail`) |
| W33 | `deviceList`, `deviceListChanged`, `deviceListUpdated`, `deviceAuthorityEnrolled`, `deviceRevocationCompleted`, `deviceRevoked` | `connection_provider.events.dart:125-192` | `chat-device-list.service.ts:59-200`; `chat-device-revocation.service.ts:169-262`; `chat.gateway.ts:134` | |
| W34 | `keyBundleUploaded`, `oneTimePreKeysUploaded`, `preKeyBundleResponse`, `ownKeyBundleStatus`, `preKeysLow`, `sessionRebuildNeeded`, `ownIdentityReplaced`, `registrationLockNonce` | `connection_provider.events.dart:41-122` | `chat-key-exchange.service.ts:163-950` | |
| W35 | `identityResetPending`, `identityResetCancelled`, `identityResetStatus`, `identityResetCancelResult`, `recoveryKeySet`, `identityBackup` | `connection_provider.events.dart:103-119` | `chat-key-exchange.service.ts:639-800` | |
| W36 | `provisioning*` replies (7 events) | `connection_provider.events.dart:136-154` | `chat-provisioning.service.ts:93-546` | |
| W37 | `error` | `connection_provider.events.dart:207` | `chat-key-exchange.service.ts:437` (+8) | |
| W38 | `recoveryKeyEnrolled` | SERVER-ONLY (no literal in `frontend/lib`) | `chat-key-exchange.service.ts:820` | |

### B3. Message kinds inside the Signal plaintext (`E2eEnvelope`, `frontend/lib/utils/e2e_envelope.dart`)

Envelope = JSON `{content,…}`; kind = string `t` (`e2e_envelope.dart:133`; absent = `msg`). **No version field.** Unknown `t` → `BOX_UNKNOWN_TYPE`, finished (consumed, dropped): friend queue `messaging_provider.box.dart:397-401`, sibling/self queue `messaging_provider.box_sibling_read.dart:238-243`. A non-string `t` matches no type (wire.md:8). Server never sees envelopes (`chat.gateway.ts` has no message event).

| id | `t` | defined | other keys | friend-queue dispatch | sibling-queue dispatch |
|---|---|---|---|---|---|
| W39 | `msg` (or absent) | `e2e_envelope.dart:134` | `content,messageType,mediaUrl,mediaDuration,mediaKey,mediaIv,mediaWidth,mediaHeight,mediaThumbHash,linkPreview{url,title,img},senderListInfo,msgId,ts,to,ttl,re{w,s,k,x},boxMedia` (`:96-260`) | `messaging_provider.box.dart:367` | `messaging_provider.box_sibling_read.dart:139` (SENT COPY, needs `to`) |
| W40 | `queue_handoff` | `:140` | `sid,sealPub` (`:145-146`) | `box.dart:276` | `box_sibling_read.dart:127`; built `:328` |
| W41 | `queue_handoff_ack` | `:144` | `sid` | `box.dart:308` | `box_sibling_read.dart:129` |
| W42 | `list_update` | `:156` | `auth` | `box.dart:327` | — (default → unknown) |
| W43 | `friend_request` | `:164` | `sid,sealPub,p{u,g,av?}` (`:165-172`) | not in the `t` switch: read by the first-contact path through its own parser (`e2e_envelope.dart:577-583`; caller not traced) | — |
| W44 | `profile` | `:179` | `av{m,k,i,r}`/`{r,x:1}`, `ts?` | `box.dart:346` | `box_sibling_read.dart:227` |
| W45 | `friend_request_sent`, `friend_accepted`, `friend_declined` | `:186-192` | `peer` / `to` | — | `box_sibling_read.dart:171-175` |
| W46 | `goodbye` | `:196` | `b?` (block), `to?` (sibling copy) | `box.dart:340` (`BOX_GOODBYE_IGNORED` if no route, `first_contact_end.dart:70`) | `box_sibling_read.dart:182-189` |
| W47 | `timer` | `:201` | `ttl,ts,to?` | `box.dart:342` | `box_sibling_read.dart:186-189` |
| W48 | `react`, `pin`, `edit`, `del` | `:246-249` | `tg{s,w},e,on,content,ts,to?` (`:256-260`) | `box.dart:383-386` | `box_sibling_read.dart:146-149` |
| W49 | `rcpt`, `typ` | `:271-272` | `k:'d'\|'r'\|'t'\|'v'`, `w:[≤100]`, `on` (`:273-274`) | `box.dart:350` | `box_sibling_read.dart:235` (refused: `BOX_SIBLING_COPY_REFUSED`) |
| W50 | `alive` | `:280` | — | — (default → unknown) | `box_sibling_read.dart:196` |
| W51 | `sync_req`, `sync_resp` | `:288-289` | `since`; `count,boxMedia,mediaKey,mediaIv` | — | `box_sibling_read.dart:205` (built `messaging_provider.box_sync.dart:152,273`) |
| W52 | `relay` | `:311` | `u,d,e` (`:312-314`) | — | `box_sibling_read.dart:218` |
| W53 | envelope flags `rl`, `ad` on frames to a FRIEND | `:303-304` | `rl:1`; `ad:[deviceIds]` | read by `box.dart` friend path | — |

### B4. Box frame and seal (binary, inside the 16384-byte blob)

| id | name | defined | format |
|---|---|---|---|
| W54 | `BoxFrame` v1 | `box_frame.dart:69-80,175-210` | `u8 v=1 ‖ u8 kind ‖ u16be senderDeviceId ‖ …`; kinds 2/3 normal; `|0x10` account-bearing (`u32be senderUserId`); `|0x20` list-bearing (`u16be len ‖ authorization JSON`); `|0x40` claim-bearing (`{"u","g"}` JSON); other kinds ≥0x10 reserved/unreadable; device 1..100; `_decode` returns null unless `body[0]==1` (`:199`) |
| W55 | `QueueSeal` v1 | `queue_seal.dart:24,58,147` | `0x01 ‖ ephPub(32) ‖ IV(12) ‖ AES-256-GCM ‖ tag`; HKDF info `"umbra.box.seal.v1\0" ‖ ephPub ‖ sealPub` |
| W56 | box signature domain | `box_wire.dart:215` / `box-signature.ts:7,18` | `"umbra.box.v1" 0x00 ‖ verb 0x00 ‖ u8(len sockId) ‖ sockId ‖ F` |
| — | media frame | `box_media_frame.dart:5-35,60` | `uint32be(len) ‖ ct ‖ zeros` on ladder rung; plaintext pad trailer `uint32be(len) ‖ "UmbraPad"` |
| — | contact backup blob | `contact_backup.dart:47,59,154-190` | payload `{v:1,domain:'fp-contacts',userId,self?,contacts:[…]}`; row `{rev,salt,ckId,wraps[{kind,ct}],blob}` (`:100-135`) |
| — | history/catch-up file | `services/backup/history_backup.dart:34` (`kHistoryBackupDomain='fp-history'`); pointer key `boxMedia` `box_catch_up.dart:228` | JSON; sync pointer carries `boxMedia,mediaKey,mediaIv` |

### B5. REST used by messaging / box / contacts

| id | path | client | backend | notes |
|---|---|---|---|---|
| W61 | `POST /box/media`, `GET /box/media/:id`, `DELETE /box/media/:id` | `box_client.dart:873,914,937` | `box-media.controller.ts:88-198` | = W09–W11 |
| W62 | `GET /backup/contacts`, `PUT /backup/contacts` | `contact_backup_service.dart:464,489` | `contact-backup.controller.ts:18-34` (30/min, 10/min `:25,39`) | row shape `{rev,salt,ckId,wraps,blob}` |
| W63 | `POST /messages/link-preview` | `api_service.dart:381` (from `messaging_provider.send.dart:827`) | `link-preview.controller.ts:17-21` | |
| W64 | `POST /notes`, `GET /note/:token`, `…/status`, `…/reveal` | `api_service.dart:319,343,364` (from `messaging_provider.send.dart:500,519`) | `secret-notes.controller.ts:32,39,69,77` | secret notes, not box |
| W65 | `POST /auth/refresh` | SW `web-push-sw.js:611-615`; Android `RevokedWakeUpCheck` | `auth.controller.ts:65` | `401 {message:'Device revoked'}` is the only revoke signal (SW `web-push-sw.js:625`) |
| W66 | `POST /users/verify-password`, `DELETE /users/account`, `GET /users/me` | account-delete flow (`AuthProvider`) | `users.controller.ts:79,94,31` | sealed goodbyes depend on the answer (wire.md:142) |

### B6. Push payloads and service-worker names

| id | name | direction | client | backend | shape |
|---|---|---|---|---|---|
| W67 | Web Push `{type:'notifier_challenge',code}` | S→device | SW `web-push-sw.js:750-752`, handler `:373-398`; Dart FCM `push_box_source.dart:71`; web bridge `web_push_bridge_web.dart:190` | `box-notifier.service.ts:101-104`; types `box-push.transport.ts:15`; TTL 600 s `:26,47-53` | `code` = 16 B b64url |
| W68 | `{type:'new_message'}` (FCM) | S→device | Android `android_fcm_local_notifications.dart:75` | `box-notifier.service.ts:186-187`; `box-push.transport.ts:16`; FCM refuses `n` (`:99-103`) | no other field |
| W69 | `{type:'new_message', n, c}` (Web Push, encrypted) | S→SW | SW `web-push-sw.js:756-759` (`typeof payload.n === 'string'`), `handleBoxWakeUp :495` | `box-notifier.service.ts:186`; type `box-push.transport.ts:17`; TTL 86 400 s `:27` | `n` = nid b64url, `c` ≥ 1 |
| W70 | Dart→SW message `local-card` | page→SW | `conversations_provider.dart:395` | CLIENT-ONLY | `{type:'local-card',conversationId,count}`; SW `web-push-sw.js:947-948` |
| W71 | Dart→SW messages `active-conversation`, `close-conv`, `sweep`, `set-badge`, `clear-badge`, `sw-version` | page→SW | `conversations_provider.dart:418`; `notification_cleaner_web.dart:32,49`; `unread_badge_sync.dart:71-72`; `pwa_app_badge_clear.dart:15`; `web_push_bridge_web.dart:293` | CLIENT-ONLY | SW `web-push-sw.js:923-962` |
| W72 | SW→page messages `box-notifier-challenge`, `push-notification-click`, `push-subscription-change` | SW→page | `web_push_bridge_web.dart:190-193,381` | CLIENT-ONLY | SW `web-push-sw.js:382,899,977` |
| W73 | IndexedDB key names `box-wake`, `box-nids`, `notifier-code` (the "box-wake" asked for is an IDB KEY, not a message) | page+SW | P30–P32 | CLIENT-ONLY | |
| W74 | Old-path SW push types `identity_changed`, `identity_reset_pending`, `identity_reset_cancelled`, `recovery_key_enrolled`, and a payload with `conversationId,unreadCount,unreadTotal,unreadConversationIds,senderName` | S→SW | SW `web-push-sw.js:768-845`; card fields `:409-410` | none (`rg` finds no emitter in `backend/src`, excluding specs) → CLIENT-ONLY | dead branches |
| W75 | SW `SW_VERSION = 8` | SW | `web-push-sw.js:23`; page asks `sw-version` (`:960`) | — | bumped on every SW change (traps.md:500) |

## C. Backend behaviour the client relies on (`backend/src/box/**`)

| id | behaviour | where | client dependency |
|---|---|---|---|
| B01 | `send` to an unknown, deleted or reaped sid: `enqueue` finds no queue row → `{result:'dropped'}` (or `over_ceiling` when `msgCount >= ceiling.msgs`) → gateway falls through to `{ok:true}`; at the ceiling `{ok:false,code:'quota_exceeded'}` | `box.service.ts:245-254,277`; `box.gateway.ts:140-149` | client cannot tell a dead queue from a live one by `send` (no block oracle); `box_session.dart:490-500` maps only `queue_full`/`quota_exceeded` |
| B02 | `live` mode never stores; unknown sid answers `{ok:true}` | `box.gateway.ts:132-136` | typing/receipts best effort |
| B03 | normal queue full: `msgCount >= 128` → `{result:'full'}` → `{ok:false,code:'queue_full'}` (cap `BOX_NORMAL_QUEUE_CAP`) | `box.service.ts:255-256`; `box.constants.ts:28`; `box.gateway.ts:140` | client maps it to `BoxSendOutcome.full` (`box_session.dart:490`); pause probe waits 1 h → 24 h (`box_device_pause.dart:7-8`); the pause/no-retry logic itself was not re-read here |
| B04 | request queue full: oldest `(seq,id)` deleted, new one stored, cap 50 | `box.service.ts:259-266`; `box.constants.ts:30` | first contact never blocked |
| B05 | global ceiling: 120 000 blobs / 6 GiB; open band 60 000 / 3 GiB; probation 7 d | `box.constants.ts:115-126,145`; `box.service.ts:267-277` | `quota_exceeded` → "servers are busy" (`box_session.dart:500`) |
| B06 | per-socket unacked window 16, round-robin across rids, oldest first; newest subscriber wins a rid | `box.constants.ts:33`; `box-delivery.service.ts:165,238,259-283` | client must ack every delivery or a slot is lost |
| B07 | per-socket rid cap 1024; over → `{rid,code:'limit'}` | `box.constants.ts:42`; `box-delivery.service.ts:75`; `box.gateway.ts:190-196` | `limit` = not gone: the rid is skipped, not dropped (`box_client.dart:676`) |
| B08 | message expiry: `createdAt` = midnight UTC send day; `expiresAt` = midnight UTC +31 d (30–31 d); expired rows excluded from delivery by `expiresAt > now()` | `box-time.ts:28-35`; `box.service.ts:458,469`; `box.constants.ts:50` | client `kBoxRedeliveryWindow` 30 d (`contact_store_inbox.dart:12`) |
| B09 | media expiry `boxMediaExpiry` = midnight UTC +15 d (14–15 d) | `box-time.ts:38-39`; `box.constants.ts:52` | fetcher gives up after receive + 14 d |
| B10 | reaper cron every 10 min: expired messages, expired media, queues never claimed (`claimBy` = next full UTC hour after 24 h) and queues idle (`touchedDay` Monday of last subscribe week; cutoff 90 + 6 days) | `box-reaper.service.ts:52-64`; `box.service.ts:736,771-790`; `box-time.ts:51-52,56-60`; `box.constants.ts:54-62` | a reaped queue answers `auth_failed` on subscribe → client drops/replaces it |
| B11 | throttles per client IP per 15 min: createQueue 120, send 1500, subscribe 60, ack 3000, deleteQueue 300, registerNotifier 30, media upload 300 / download 3000 / delete 300 | `box.constants.ts:155-166`; gateway `@Throttle` `:88,128,160,199,226,252` | refusal rides the ack as `rate_limited`+`retryAfterMs` (`box-throttler.guard.ts:136-137`); an event with no ack callback → `disconnect(true)` (`:91`) |
| B12 | an `ack` naming a message pushed to THIS socket and not yet acked skips the ack limit once | `box-throttler.guard.ts:69-70,102`; `box-delivery.service.ts:178` | acks of junk still flow |
| B13 | unexpected handler throw → `{ok:false,code:'internal'}` on the ack, never an `exception` event | `box-ack.filter.ts:16-35` | |
| B14 | push coalescing 2.5 s debounce / 10 s max | `box.constants.ts:151-152`; `box-notifier.service.ts:137-145` | |
| B15 | challenge code accepted 10 min; 1 challenge per token | `box.constants.ts:64`; `box.gateway.ts:267-272` | |
| B16 | unknown-sid media upload is stored and charged (open band, 1 GiB/day/sid in memory, 100 000 sids) | `box-unknown-sid-budget.ts:29`; `box.constants.ts:98,103`; `box-media.controller.ts:136`; `box.service.ts:164,533` | no dead-sid oracle (new since 0.2.120) |
| B17 | box registered only when `BOX_ENABLED=true` | `app.module.ts:90-96` | client treats `Invalid namespace` as "no box" (`box_client.dart:403-404`) |

## D. Delta since 0.2.120 (`git diff v0.2.120..HEAD`)

| id | change | where | wire/persisted effect | 0.2.120 client still works? |
|---|---|---|---|---|
| D01 | box times coarse (migration 0034): `box_msgs.createdAt` day, `expiresAt` +31 d, `box_media.expiresAt` +15 d, `claimBy` hour, `touchedDay` Monday; new column `box_msgs.seq`, index `idx_box_msgs_rid_seq` replaces `idx_box_msgs_rid_created` | `backend/migrations/0034_box_coarse_timestamps.sql:28-56`; `box-time.ts:28-60`; `box-msg.entity.ts:46` | server-only; no client reads any time | yes: delivery order is still oldest-first, now by `seq`; message life 30–31 d instead of exactly 30 d |
| D02 | `contact_backups.updatedAt` day stamp (migration 0035) | `backend/migrations/0035_contact_backup_day_stamp.sql:11`; `contact-backup.service.ts:20` | server-only ("No client reads the column") | yes |
| D03 | `box_notifiers.verifiedAt` dropped (migration 0036) | `backend/migrations/0036_box_notifiers_drop_verified_at.sql:14`; down script `backend/migrations/down/0036_box_notifiers_drop_verified_at.down.sql` | server-only | yes forward; **backend rollback to ≤0.2.127 needs the down script** |
| D04 | SW 6→8: `notifier-code` IndexedDB key; Apple endpoint posts + closes a silent card for `notifier_challenge` | `web-push-sw.js:23,341-398` | new IDB key; no payload change | yes: old SW + new page → `takeKeptBoxCode` finds nothing; new SW + old cached page → page ignores the key and still receives `box-notifier-challenge` |
| D05 | `boxntf_v1` gains optional `refused`, `noCode`; `v` stays 1 | `contact_store_notifiers.dart:13-80` | persisted | yes: the 0.2.120 `decode` reads only `v,target,nids` and its `encode` writes only those (`git show v0.2.120:frontend/lib/services/contacts/contact_store_notifiers.dart`, lines 13-35), so an old build drops `refused`/`noCode` on its next write; only reachable where two builds share storage (a cached web bundle) |
| D06 | `searchUsers` throttle 100→600/15 min; answers serialised per socket | `chat.gateway.ts:526-529`; `chat-search.service.ts` | wire behaviour only | yes (old client already pairs by order) |
| D07 | Web Push "already announced" check compares message ids, not `newest` | `box-notifier.service.ts:178,201` | server-only | yes |
| D08 | unknown-sid upload now stored/charged | `box-media.controller.ts:136`; `box-unknown-sid-budget.ts:29` | HTTP behaviour; same status codes | yes |
| D09 | new prefs key `contact_backup_due_<u>` | `contact_backup_service.dart:112` | persisted | yes: an old build never reads it |
| D10 | `BoxMediaStore.deleteAccount` (all three impls); account delete wipes audio, media, backup due, diag | `box_media_store*.dart`; `encryption_provider.dart:4569-4591` | persisted-wipe only | n/a (client-local) |
| D11 | gone-account teardown retires queues over the box before wipe | `gone_account_teardown.dart:26`; `connection_provider.box.dart:92,143` | `deleteQueue` calls | yes |
| D12 | carried device list re-hold at the pinned version (0.2.125) | `device_list_cache.dart:243` | no wire change | yes |
| D13 | `messaging_provider.events.dart` +8 lines (clears reply quotes on delete-for-me) | `messaging_provider.events.dart:104` | local effect | n/a |
| D14 | NO client wire name (account event, box event, `t` kind, box frame kind, REST path, push field) added, removed or renamed | `git diff v0.2.120..HEAD -- frontend/lib/utils/e2e_envelope.dart frontend/lib/services/box/box_wire.dart frontend/lib/services/box/box_frame.dart frontend/lib/services/box/box_client.dart` prints nothing; neither does the same diff over `box_envelope.dart`, `queue_seal.dart`, `socket_service.dart`, `connection_provider.events.dart`, `backend/src/box/box-wire.ts:1`, `box.gateway.ts`, `box-signature.ts` (run in the verification pass) | — | yes |

## E. Names that can never be renamed

An old client (0.2.120 APK, cached web bundle) or stored data depends on each:

1. Every `e2e_<u>_…` row literal in A1–A3 and the `e2e_<u>_` namespace itself (the wipes select by prefix: `encryption_service.dart:6839,2489`; `sealed_web_content_kv.dart:97`; `native_content_store.dart:126-131`).
2. `contact_v1_<peerId>`/`_self` and the JSON keys of `ContactRecord`, `ContactQueue`, `ContactOutbound`, `settings.boxPin`, `box{at,addr,kept,bundles}`, `ra`, `legacy{…}`; version field `v` (P01, `contact_record.dart:684`). Backup payload `v:1`, `domain:'fp-contacts'` (`contact_backup.dart:47,59`); a blob `v != 1` refuses (`:154-157`).
3. `fp_content.db`, tables `content_records(k,kid,v,vi)` and `content_meta_rows(k,v)`, `schemaVersion 1` with no `onUpgrade`, meta keys `active_kid`, `shred_gen`, `shred_done_gen` (P27).
4. `flutter.` localStorage prefix (`content_kv.dart:113`), IndexedDB names `umbra-box-media`/`media`, `fireplace-push`/`kv`, keys `box-nids`, `box-wake`, `notifier-code`, `pending-deep-link`, `wake-session` (SW and page share them; a cached old SW iPhone never updates, traps.md:500).
5. Native dir `<appSupport>/box_media/<u>/<id>` and `.del` suffix (P28), IDB key `<u>:<id>(.del)`.
6. Box socket: namespace `/box`; event names `createQueue`, `send`, `subscribe`, `ack`, `deleteQueue`, `registerNotifier`, `msg`; every frame's `v:1`; field names (`kind,authPub,sig,sid,blob,mode,subs[{rid,sig}],rid,id,platform,token,code,queues[{nid,sig}]`); answer codes (B1); the signature domain `"umbra.box.v1"` and per-verb field layout (`box_wire.dart`, `box-signature.ts`); frame sizes 16384 / ids 32 B / 16 B.
7. REST: `/box/media` (+ headers `Box-Sid`, `Box-Delete-Hash`, `Box-Delete-Secret`), `/backup/contacts`, `/messages/link-preview`, `/notes`, `/note/:token…`, `/auth/refresh` with the exact `401 {message:'Device revoked'}` (SW depends on it).
8. Envelope kinds `t`: `msg`(absent), `queue_handoff`, `queue_handoff_ack`, `list_update`, `friend_request`, `profile`, `friend_request_sent`, `friend_accepted`, `friend_declined`, `goodbye`, `timer`, `react`, `pin`, `edit`, `del`, `rcpt`, `typ`, `alive`, `sync_req`, `sync_resp`, `relay`; keys `msgId,ts,to,ttl,re{w,s,k,x},boxMedia,tg{s,w},e,on,k,w,rl,ad,u,d,since,count,av{m,k,i,r,x},p{u,g,av},auth,sid,sealPub,peer,b,senderListInfo` — any rename silently drops messages on old clients (default → finished).
9. `BoxFrame` first byte `v=1` and kind bytes 2,3,0x12,0x13,0x32,0x33,0x52,0x53; `QueueSeal` byte 0x01 and HKDF info `umbra.box.seal.v1`; media trailer magic `UmbraPad` and the `uint32be(len)` frame.
10. Push payload fields `type:'new_message'|'notifier_challenge'`, `n`, `c`, `code`; SW↔page message `type` strings in W70–W72; account events in B2 that old clients still emit/listen (`socketReady`, `searchUsers`/`searchUsersResult`, `setRequestQueue`/`requestQueueSet`, `getOwnRequestQueues`/`ownRequestQueues`, device-list and key-exchange events).

## Doc drift

1. `docs/agents/traps.md:487` says "Logout keeps the local contact list; only the forgotten-passcode erase and account delete wipe it". Since 0.2.127 a web logout can also wipe it: the logout dialog's opt-in runs `DeviceLocalDataEraser.eraseEverything` (`frontend/lib/screens/settings_screen.dart:422-431`, `frontend/lib/widgets/dialogs/logout_dialog.dart:12`). The same trap cites `settings_screen.dart:183` for `clearAllKeys` (the call is `clearEncryptionKeys` at `:184`; `:183` is `disconnect`) and `passcode_gate.dart:112` (the call is at `:115`).
2. `docs/contracts/wire.md:155` names the catch-up stamp `e2e_<uid>_boxsync_v1` like the other account rows and says a device "back after more than 10 min off the box" asks a sibling. The row is stored in raw `SharedPreferences` (`frontend/lib/services/box/box_catch_up.dart:357`), and on Android the content store removes that copy at every open (`frontend/lib/services/encryption/native_content_store.dart:256-272,488-507`), so by the code the stamp does not survive an Android cold start (Summary 3). The doc does not say which store holds it.
3. `frontend/lib/services/box/box_catch_up.dart:352-353` ("The SharedPreferences row … Device-local") and `messaging_provider.box_sync.dart:14` ("a restart keeps it") assume the row survives a restart; same code as item 2.
4. `docs/contracts/wire.md:7` lists the envelope keys `{content … av?}` without `sid`, `sealPub`, `p`, `peer`, `b`, which `E2eEnvelope` defines (`frontend/lib/utils/e2e_envelope.dart:145-146,165,188,197`); they appear only in later bullets (`wire.md:119,135,139`). Incomplete list, not a contradiction.
5. `frontend/lib/services/encryption/sealed_web_content_kv.dart:62-96` describes 17 sealed families; the native store field-seals 4 (`native_content_store.dart:126-131`) and keeps the rest as cleartext rows inside the SQLCipher file. The two backends differ; no doc claims otherwise, recorded because a refactor that moves a row between families changes what is sealed on web only.
6. No numeric disagreement found between `wire.md:65-79` and `backend/src/box/box.constants.ts:28-166` for: queue caps 128/50, window 16, rid cap 1024, subscribe/notifier batch 256, token 4096, TTLs, ceilings, probation 7 d, coalescing 2.5 s/10 s, challenge 10 min, the nine throttles.

## Not verified

- Summary 3 / P21 (Android loses the catch-up stamp at a cold start): every step is read from code; nothing was run. The one inferred step is ordering (the unawaited drain finishing before the first `catchUpTick`).
- Per-key "readers/writers" come from `rg` hits and the bodies read here, not a call graph. `BoxInbox`/`BoxSession` call sites of the P10 writers were not listed. Journal-before-ack and ack-before-read ordering (`wire.md:87`) was NOT re-verified in `box_inbox.dart`; this file makes no claim about it.
- `lsp references` was run for one symbol only (`BoxCatchUp.markKey`, server still indexing). Other public key helpers were traced by `rg` over `frontend/lib` (test files excluded).
- `wipeOriginStorage` (what the web erase deletes) was not opened; the "eraser" column assumes it removes localStorage and IndexedDB of the origin.
- The pause / never-retry reaction to `queue_full` (B03) and the `FriendsProvider` answer pairing (W12) were not read.
- Where `friend_request` (W43) is dispatched from: only its parser was located.
- `EncryptionService` internals (Signal stores, `fp_content_db_key_v1`, `fp_passcode_*`, `identity_record_v1`, …) are out of scope and not inventoried; A2 lists only the rows messaging and box code use.
- W74 "no backend emitter" is a negative `rg` over `backend/src` (non-spec files).
- `docs/agents/traps.md:445-530` was read with long lines cut at 768 chars (lines 459, 506, 513 partially). `docs/contracts/wire.md` lines 7-11 and 64-157 were read whole; lines 12-63 (key exchange, device list, provisioning, recovery) only by heading match, so the payload shapes of W15–W27 and W33–W36 are cited to the backend DTO files, not checked field by field.
- Interop verdicts in section D come from reading both versions of the code, not from running a 0.2.120 build against HEAD.
- `frontend/docs/e2e-invariants.md` and the stale `.planning/cleanup` audit were not consulted.

## Verification pass

Re-checked against the code line after the first draft; what changed:

| claim | checked at | result |
|---|---|---|
| `boxsync_v1` may be moved out of prefs on native | `native_content_store.dart:256-272,488-507`; `content_kv_opener_io.dart:39,94,112`; `box_catch_up.dart:75-76,357-359`; `messaging_provider.box_sync.dart:26-34`; LSP refs of `markKey` (4, all in `box_catch_up.dart`) | upgraded from "can read null" to a traced chain: Android removes the prefs copy at every store open; null stamp = no catch-up. Summary 3, P21 and Doc drift 2–3 rewritten |
| journal row "removed when message proven stored" (P10) | `contact_store_inbox.dart:319-320,341-350,376-379` | WRONG as written (copied from wire.md). The store deletes a row when it is consumed AND acked; fixed |
| `clearBoxUnsent` runs "at disconnect" (P19) | `messaging_provider.dart:1128,1163`; `connection_provider.box.dart:157-160`; `connection_provider.lifecycle.dart:161-172`; `connection_provider.dart:875` | it runs in `clearAll()`, reached only on logout and fresh device life, not on a plain disconnect; fixed |
| `pendsend_v1_` is a live family (P13) | `encryption_service.dart:6765-6800` | no writer at HEAD; row rewritten as legacy-only |
| logout keeps contact rows | `connection_provider.lifecycle.dart:161-172`; `settings_screen.dart:43,422-431` | holds for native; web has an opt-in whole-origin erase. Legend fixed, Doc drift 1 added |
| `send` to a dead sid answers `{ok:true}` | `box.service.ts:245-254`; `box.gateway.ts:139-149` | holds; line numbers corrected (were 244-253) |
| `queue_full` at 128, request queue drops oldest at 50 | `box.service.ts:255-266`; `box.constants.ts:28,30` | holds; lines corrected |
| open band vs whole ceiling by `established` | `box.service.ts:267-277` | holds |
| window 16, rid cap 1024 | `box-delivery.service.ts:75,165,238,283` | holds |
| `registerNotifier` / `createQueue` / `ack` answers | `box.gateway.ts:107-112,217,265-289` | hold; lines corrected |
| push shapes | `box-notifier.service.ts:101-104,186-187` | hold; lines corrected |
| every SW line reference | `web-push-sw.js` (`rg -n` of each literal) | 16 references were off by 2–270 lines (taken from a truncated read); all replaced |
| `_decrypted_` / `decrypt_raw_v1_` definitions, wipe keep-set, `clearAllKeys` sweep | `encryption_service.dart:2487-2516,6836-6862,6943-6952` | hold; lines corrected (were 60 lines off) |
| native sealed families | `native_content_store.dart:126-131` | holds; lines corrected |
| no wire name changed since 0.2.120 | `git diff --stat v0.2.120..HEAD` over 11 wire files prints nothing | holds; D14 now names the files |
| 0.2.120 reader tolerates the new `boxntf_v1` keys | `git show v0.2.120:…/contact_store_notifiers.dart` lines 13-35 | holds; D05 now says an old writer drops them |
| 0036 down script "missing" | `ls backend/migrations/down` | WRONG: it exists at `backend/migrations/down/`; the drift item was deleted |
| `deleteQueue` → `auth_failed` is success; `limit` is not "gone" | `box_client.dart:747,676` | hold; lines added |
| media headers | `box_client.dart:875-876,938` | hold |
| doc-drift items about `wire.md:106` (media id length) and `wire.md:81` (`.del` location) | re-read `wire.md:81,96` | not drift (the second quoted a code comment, not the doc); both deleted |
| counts in Summary | `rg -c` on this file; `tools/acct_events.json`; `rg -c "static const String type"` | placeholder replaced; the first account-event numbers were guesses and are now computed |

## Commands used

```
git rev-parse v0.2.120 v0.2.121; git log --oneline v0.2.120..HEAD
git diff --stat v0.2.120..HEAD -- frontend/lib/services/box frontend/lib/providers/messaging frontend/lib/providers/messaging_provider.dart frontend/lib/services/contacts frontend/lib/utils/e2e_envelope.dart backend/src/box docs/contracts/wire.md frontend/web/web-push-sw.js
git diff v0.2.120..HEAD -U0 -- <web-push-sw.js, box_push_nids_web.dart, box_notifiers.dart, contact_store_notifiers.dart, contact_backup_service.dart, backend/src/box/entities, chat.gateway.ts, chat-search.service.ts, contact-backup.*, box-media.controller.ts, box-notifier.service.ts>
rg -n "e2e_\$|_v[0-9]" frontend/lib/{providers,services/box,services/contacts}   # key literals
rg -n "SharedPreferences|indexedDB|getApplicationSupportDirectory|\.setString\(" <scoped dirs>
rg -n "@SubscribeMessage|\.emit\(" backend/src/chat backend/src/box
python .planning/messaging-refactor/tools/acct_events.py          # account socket table
rg -n "'local-card'|'box-wake'|'notifier-code'|notifier_challenge|'new_message'" frontend/lib backend/src
rg -c '^\| P[0-9]+ ' keys-wire.md ; rg -c '^\| W[0-9]+ ' keys-wire.md ; rg -c '^\| B[0-9]+ ' keys-wire.md ; rg -c '^\| D[0-9]+ ' keys-wire.md   # 34 / 71 / 17 / 14
rg -c "static const String type" frontend/lib/utils/e2e_envelope.dart   # 21
git diff --stat v0.2.120..HEAD -- <e2e_envelope.dart box_wire.dart box_frame.dart box_client.dart box_envelope.dart queue_seal.dart socket_service.dart connection_provider.events.dart box-wire.ts box.gateway.ts box-signature.ts>   # empty
git show v0.2.120:frontend/lib/services/contacts/contact_store_notifiers.dart
lsp references --file frontend/lib/services/box/box_catch_up.dart --line 354 --symbol markKey --timeout 180
```

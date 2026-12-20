# Web storage durability: what a browser kill loses (#329)

**Date:** 2026-12-20 · **Status:** design study, docs only, nothing built · **Master:** `9cc9f585`
**Checked by the lead (2026-12-20; the study's agent ran on a smaller model than set):** the code citations (`session_cipher.dart:97`, `box_inbox.dart:22-36, 266-292`, `content_kv.dart:16-26, 79-92`, `signal_stores.dart:28-34, 238-248`); Chromium `local_storage_impl.cc` at `281bacc7` (`kCommitDefaultDelaySecs = 5`, `kMaxCommitsPerHour = 60`, `kMaxBytesPerHour = kPerStorageAreaQuota`, 10 MiB); WebKit `transactionDuration { 500_ms }` (:46, :229-244); Firefox `kFlushTimeoutMs = 5000` (:285); the IndexedDB spec's strict and relaxed wording; Chrome 121 as the relaxed default. All match. Not checked: the cost estimates (§3), the iOS swipe-away and renderer-crash inferences.
**Owner:** kept for the phase-4 gate (program §2.1 items 36, 37).
**Scope:** issue #329; program doc `docs/plans/2026-12-15-messaging-refactor-program.md` §2.1 item 34 (line 131), §10 row 11 (line 362). The code this touches is the frozen encryption layer (§2, line 55). Nothing here changes it; any change there needs the owner's OK at the phase-4 gate.

## 0. Verdict

- **Root cause.** On web, every piece of E2E state (Signal sessions and keys, content keys, decrypted messages, the box delivery journal, unsent rows, read marks) lives in `localStorage`. No browser gives a page any signal that a `localStorage` write is on disk. Chrome commits each origin's changes to disk in one batch, at least 5 s after the first change and up to minutes later under its rate limits. The app treats "`setItem` returned" as "committed" and then acts on it outward: it sends the ciphertext and acks the relay.
- **Proper fix (Option A):** move the web E2E keyspace, with the same key names, to one IndexedDB object store, and resolve every write only on the transaction's `complete` event. The existing ordering (session stored before the ciphertext leaves; journal written before the ack) then becomes true. All five symptoms are fixed and no box or messaging code changes.
- **Ack ordering alone (Option B)** is already the code's order. Without a durable store it can only be enforced with a timer, which is a hotfix. It would never fix the Signal rollback.
- **Forcing a `localStorage` commit (Option C) is impossible.** The standard `Storage` interface has no flush, and the only Chromium switch for faster commits is browser-internal.
- **No proper fix exists outside the encryption layer.** Every durability guarantee depends on the storage backend behind `ContentKv`/`SigWebKv`. The one outside-the-layer PR worth doing now would only measure the rollback, not fix it (§6).

## 1. What fails, and why

### 1.1 Where each symptom's state lives (code as of `9cc9f585`)

| # | Symptom | State that rolls back | Where it is written |
|---|---|---|---|
| S1 | Read marks come back | `e2e_<uid>_boxseen_v1` | `encryption_service.dart:5371` (key), written through `ContentKv` (`encryption_service.dart:248-265`) |
| S2 | Cleared chat comes back | `e2e_<uid>_decrypted_*` rows and the purge backlog | `ContentKv`; sealed family list `sealed_web_content_kv.dart:96-98` |
| S3 | Sent rows turn red again | `e2e_<uid>_boxunsent_v1_<tempId>` (its removal after ✓✓ is lost) | `saveBoxUnsent` / removal, `encryption_service.dart:5841-5876` |
| S4 | An acknowledged message is gone | journal row `e2e_<uid>_boxin_v1_*` written, then the relay acked and the blob deleted | `contact_store_inbox.dart:210-262` → `box_inbox.dart:260-292` |
| S5 | Friend's next messages are `DECRYPT_BAD_MAC` | Signal `SessionRecord` `sig_e2e_<uid>_session_*` | `SecureSessionStore.storeSession`, `signal_stores.dart:1051-1059` |

All five live in one `localStorage` area:
- **Content side.** `EncryptionService._sharedPrefs` returns a `ContentKv` (`encryption_service.dart:248`). On web that is `SealedWebContentKv` over `SharedPreferences` (`content_kv_opener_stub.dart:55-70`, `sealed_web_content_kv.dart:107`). Its fallback `PrefsContentKv` uses the same `SharedPreferences` (`content_kv.dart:79-91`).
- **Signal side.** `DualStorage` on web uses `SharedPreferencesAsync`, which is `localStorage` (`signal_stores.dart:30-33`, `:239-248`), wrapped by `SealedWebSignalKv`.
- **Keys.** The content and sig keys sit in `flutter_secure_storage`. On web that is also `localStorage`, with its raw AES master key in the `FlutterSecureStorage` entry (`signal_stores.dart:36-50`; traps.md line 281).

**The code already demands durability and the web backend breaks that contract.** `ContentKv` says writes "return the commit result … An implementation must never report success for a write it cannot prove committed" (`content_kv.dart:21-25`). On web, `setString` returns `true` once `localStorage.setItem` ran in the renderer (`sealed_web_content_kv.dart:546`). That proves nothing about disk. The chosen backend's own comment gives the old reasoning: "localStorage writes are synchronous in JS and survive tab close" (`content_kv.dart:81-83`). That is true for a tab close and false for a process kill.

### 1.2 Browser behaviour (primary sources)

**Chromium** (source pinned at `281bacc7`):
- **Batched, delayed commit.** Changes go into a `CommitBatch` and are committed after `kCommitDefaultDelaySecs = base::Seconds(5)`, "in anticipation of other values being set, so changes are batched" ([local_storage_impl.cc L45-L59](https://github.com/chromium/chromium/blob/281bacc7a4eac2cc71d3661e194bb1995c36e120/components/services/storage/dom_storage/local_storage_impl.cc#L45-L59)).
- **Rate limits stretch the delay to minutes.** `kMaxCommitsPerHour = 60` and `kMaxBytesPerHour = kPerStorageAreaQuota`, which is 10 MiB ([dom_storage_constants.h L14](https://github.com/chromium/chromium/blob/281bacc7a4eac2cc71d3661e194bb1995c36e120/components/services/storage/dom_storage/dom_storage_constants.h#L14)).
  - The delay is `max(5 s, commit-rate delay, data-rate delay)`. Each limiter's delay is `1 h × samples / rate − time since the area opened` ([storage_area_impl.cc L38-L48](https://github.com/chromium/chromium/blob/281bacc7a4eac2cc71d3661e194bb1995c36e120/components/services/storage/dom_storage/storage_area_impl.cc#L38-L48), [L686-L699](https://github.com/chromium/chromium/blob/281bacc7a4eac2cc71d3661e194bb1995c36e120/components/services/storage/dom_storage/storage_area_impl.cc#L686-L699)).
  - So a busy area averages at most one commit per minute, and a 600 KB burst uses about 3.5 min of byte budget.
  - The issue's measurements fit this: 2-15 s lost on a quiet page, 39 s after a 200 KB burst, more than 90 s after a 600 KB burst. So does the 2026-12-20 loss "within a minute" of a send.
- **One batch per commit.** `CollectCommit` writes "all our changes in a single batch" ([storage_area_impl.cc L709-L768](https://github.com/chromium/chromium/blob/281bacc7a4eac2cc71d3661e194bb1995c36e120/components/services/storage/dom_storage/storage_area_impl.cc#L709-L768)). A kill therefore rolls the whole origin back to one earlier moment, consistently. Sessions, journal, records and keys roll back together. §3.1 explains why this matters.
- **Why a normal close or reload is safe.** When the last renderer binding goes away, `OnNoBindings` schedules an immediate commit ([local_storage_impl.cc L124-L130](https://github.com/chromium/chromium/blob/281bacc7a4eac2cc71d3661e194bb1995c36e120/components/services/storage/dom_storage/local_storage_impl.cc#L124-L130)). An orderly `ShutDown` commits every area ([L296-L304](https://github.com/chromium/chromium/blob/281bacc7a4eac2cc71d3661e194bb1995c36e120/components/services/storage/dom_storage/local_storage_impl.cc#L296-L304)).
  - Only a killed browser or storage process loses the pending batch. That includes the headless case where closing the last tab ended the process (traps.md line 576). [INFERENCE] A renderer-only crash ("Aw, Snap") should not lose data, because the map lives in the storage service. Not tested.
- **The only "commit faster" switch is internal.** `EnableAggressiveCommitDelay` (1 s) is reached only through the browser-side `StorageServiceImpl::EnableAggressiveDomStorageFlushing` ([storage_area_impl.cc L153-L155](https://github.com/chromium/chromium/blob/281bacc7a4eac2cc71d3661e194bb1995c36e120/components/services/storage/dom_storage/storage_area_impl.cc#L153-L155), [storage_service_impl.cc L81-L83](https://github.com/chromium/chromium/blob/281bacc7a4eac2cc71d3661e194bb1995c36e120/components/services/storage/storage_service_impl.cc#L81-L83)). Pages cannot reach it.

**WebKit (Safari, iOS PWA)** wraps `localStorage` writes in a SQLite transaction committed `500_ms` later ([SQLiteStorageArea.cpp L46, L229-L244](https://github.com/WebKit/WebKit/blob/b8f68caba266a9948c0b264d34784bc5e70a2aa1/Source/WebKit/NetworkProcess/storage/SQLiteStorageArea.cpp#L229-L244)). The window is shorter but not zero, and there is still no signal to the page.

**Firefox** flushes `localStorage` on a `kFlushTimeoutMs = 5000` timer ([ActorsParent.cpp L285](https://github.com/mozilla-firefox/firefox/blob/f6498ea8bb27b2d48a4013fab10d622125f33557/dom/localstorage/ActorsParent.cpp#L285)).

**The standard gives no way to flush.** The `Storage` interface has `length`, `key`, `getItem`, `setItem`, `removeItem`, `clear`, and nothing else ([HTML §12.2.1](https://html.spec.whatwg.org/multipage/webstorage.html#the-storage-interface)).

**`navigator.storage.persist()` does not help.** It changes only whether a bucket may be evicted under storage pressure ([Storage §7.1](https://storage.spec.whatwg.org/#storage-pressure)), not commit timing. The app already calls it at boot (`main.dart:118-127`, `utils/storage_persist_web.dart:7-17`). Web A was in fact not persistent (`STORAGE_NOT_PERSISTENT`, `.planning/release2-review/diag-webA-rollback.txt:79,85`), but that is unrelated to this loss.

### 1.3 Why S5 is the bad one (Signal ratchet)

libsignal's `encrypt` stores the advanced `SessionRecord` before it returns the ciphertext (`third_party/libsignal_protocol_dart/lib/src/session_cipher.dart:97`). Decrypt stores it too (`:115`, `:151`). The order is right; the store is not durable.

The 2026-12-20 drive (issue #329, 2nd-to-last comment):
1. Web A sent three texts that reached the Samsung.
2. Within a minute the browser process died.
3. A came back with a session from before those sends.

The Samsung's next five messages were built on A's ratchet state as of those sends. [INFERENCE] The state included ratchet material A had advanced with those sends and then lost.

A logged five `DECRYPT_BAD_MAC` (`diag-webA-rollback.txt:105,112,115,118,121`), and the diag has no `SESSION_STORE_DELETE` row (`diag-webA-rollback.txt`, 0 matches), so no code deleted the session. It then rebuilt (`SESSION_ARCHIVED_FOR_REBUILD`, `BOX_FRIEND_REKEYED`, `:109,111`) and decrypted the next message. **Those five can never be read on that device**: the private key they need is gone.

The relay ack is not involved here. [INFERENCE] The five were journaled and acked normally after the restart (the diag shows no journal failure). **Only rule W1 below (session durable before the ciphertext leaves) prevents this.**

## 2. The invariant the fix must give

- **W1.** No ciphertext leaves the device before the Signal state that produced it is durable.
- **W2.** No relay ack is sent before the journal row of that delivery is durable. This is already the code's order: "JOURNAL before ack" (`box_inbox.dart:25-27`). `_journal` acks only after `journalDelivery` returned a row whose `kv.setString` answered `true` (`box_inbox.dart:269-288`, `contact_store_inbox.dart:241,256`).
- **W3.** No user-visible state is reported as done before it is durable: ✓✓ clears the unsent row, a read mark is set, a chat is cleared.
- **W4.** Rows that must agree reach disk together or in a safe order. W4 covers the session + replay row of one decrypt (`encryption_service.dart:3535-3562`), the content key + the first row sealed under it, and the journal row + its local-id counter (`contact_store_inbox.dart:239-241` orders the counter first on purpose).

W1-W3 need **a write call that resolves only when the data is durable**. Then the code above keeps its ordering and becomes correct. W4 needs the new backend to keep the "everything rolls back together" property that the shared Chromium batch gives today.

## 3. Options

### Option A — the web E2E keyspace in IndexedDB (recommended)

**Design.**
- One database, e.g. `fireplace-e2e-kv`, with **one object store `kv`**. String key → string value, **the same key names as today** (`sig_e2e_*`, `flutter.e2e_*`, `fp_*`, the `FlutterSecureStorage` entries; see §5).
- With one store, every readwrite transaction overlaps every other. IDB runs overlapping readwrite transactions strictly in creation order, and a later one sees the earlier one's writes ([IndexedDB §2.7.2](https://w3c.github.io/IndexedDB/#transaction-scheduling)). That holds across tabs too, so W4 ordering comes from the browser.
- `setString`/`remove` resolve on the transaction's `complete`, never on the request's `success`. The repo already does this outside the layer (`services/box/box_media_store_web.dart:96-120`).

**Durability mode.** `durability` is a per-transaction hint: `"strict"`, `"relaxed"` or `"default"` ([IndexedDB §2.7, durability hint](https://w3c.github.io/IndexedDB/#transaction-durability-hint)).
- **`"relaxed"` already fixes #329's failure mode.** It completes "as soon as all outstanding changes have been written to the operating system". A killed browser process cannot take OS-buffered data with it.
- **`"strict"`** completes only after the changes are "written to a persistent storage medium". It also covers an OS crash or power loss, such as a phone battery dying.
- Chrome made `"relaxed"` the default in Chrome 121 to match Firefox and Safari. It names migrations as the case that needs `"strict"` ([Chrome blog](https://developer.chrome.com/blog/indexeddb-durability-mode-now-defaults-to-relaxed)).

Proposal: pass `"strict"` explicitly for every transaction that W1/W2 depend on (session, identity, prekey and content-key rows, journal rows, the migration), and for everything else at first. Measure p95 write time on the Samsung and an iPhone in the kill drive. Relax a family only with numbers in hand (owner question 2).

**Reads stay synchronous.** `ContentKv` requires sync reads from a loaded view (`content_kv.dart:16-20`). The store loads everything once at open (`getAll`), as the Android SQLCipher store does (`native_content_store.dart:92-96`). `reload()` re-reads IDB, which is the same order of cost as today's full `localStorage` enumeration, measured at 65-77 ms (`content_kv.dart:96-99`). The Signal side is already async (`AsyncKv`, `signal_stores.dart:223-227`). Its production implementation `_SharedPrefsAsyncKv` (`:239-248`) is the exact seam to swap. `SealedWebSignalKv` and `WebSignalKvStore` sit on top unchanged.

**W4 inside one decrypt.** Today the session store (libsignal, `session_cipher.dart:151`) and the replay row (`encryption_service.dart:3555-3557`) are two separate writes. They are milliseconds apart, so Chromium almost always commits them in the same batch. With per-write durable transactions, a kill between them would leave a consumed ratchet key with no plaintext. The retry then hits DuplicateMessage, a permanent "[Decryption failed]" (`content_kv.dart:38-46`, the 2026-07-29 incident class).

An IDB transaction cannot stay open across Dart `await`s on WebCrypto: it auto-commits when it has no pending requests ([IndexedDB, transaction lifetime](https://w3c.github.io/IndexedDB/#transaction-lifetime)). So A needs a **write batch**: inside `decrypt`'s locked step, buffer the session put and the replay put, then commit both in one readwrite transaction before `decrypt` returns. This is a contained change inside `EncryptionService.decrypt` and the store adapter. libsignal is not touched.

**Keys move too, or A makes things worse.** If a content or sig key is minted into `localStorage` (lagging) and a row sealed under it is written durably into IDB, a kill leaves a durable row with no key. `SealedWebSignalKv` then throws `SigStoreUnreadable` and E2E stays down (`sealed_web_signal_kv.dart:21-23`). This would be a new, permanent failure that the shared batch prevents today. So `ContentKeyManager`'s web `SecureKv` (`secure_kv.dart:9-14`; today `FlutterSecureStorageKv` in `content_kv_opener_stub.dart:61-64` and in `DualStorage._openWeb`) must move to the same IDB store, keys included.

A parity port keeps the master key raw, which is the same "obfuscation, not encryption" at rest as today (`signal_stores.dart:44-50`). A non-extractable `CryptoKey` in IDB is the real at-rest fix that comment names. It is a separate decision and not needed for #329.

**Multi-tab and Web Locks.** The Web Locks stay as they are. They serialize read-ratchet-write across tabs:
- `fireplace-e2e-session-<uid>-<peer>` (`encryption_service.dart:3417`; `sealed_web_signal_kv.dart:37`; runner `session_cross_context_lock_web.dart:9-52`);
- `fireplace-e2e-sig-keys` (`:53`);
- `fireplace-e2e-content-keys` (`sealed_web_content_kv.dart:55`).

IDB serialization does not replace them: it orders single transactions, not a read → crypto → write sequence. IDB reads are fresh across tabs, which is what `SharedPreferencesAsync` was chosen for (`signal_stores.dart:30-33`). Never bump the database version after v1 without an `onversionchange` close, or an old tab blocks the upgrade.

**Migration (once per origin).** Under a new exclusive Web Lock:
1. Read every `localStorage` key of the moved families, plus the `FlutterSecureStorage` entries, verbatim. Values stay sealed and nothing is re-sealed. Write them all in **one `"strict"` transaction** together with a marker `kv_moved_v1`.
2. Only after `complete` does the backend switch to IDB.
3. The `localStorage` copies stay as a frozen snapshot. They are deleted in a later release, with the owner's OK: deletion is irreversible, and the copy is the only fallback if the IDB copy turns out bad.
4. A kill during step 1 loses nothing: no marker, so the next boot redoes the copy from the untouched source.

**The mixed-version hazard.** An old-build tab left open writes `localStorage` while a new-build tab writes IDB. That is a split brain on the ratchet and means more `BAD_MAC`. Proper cutover in **two releases**:
- **Release N (fence-aware), no storage change.** Before the first store open, the app checks whether `fireplace-e2e-kv` exists with `kv_moved_v1`. If it does, E2E stays down with "reload / close other tabs". It fails closed and never reads the stale `localStorage`.
- **Release N+1 (move).** Ships the migration.
- **What this covers.** A tab of N alive during N+1's migration stops itself the moment it next opens the store. A rollback from N+1 to N is harmless: it is down, not corrupting.
- **Residual risk.** A pre-N tab still open across two releases. A rollback to a pre-N build, which would read the frozen snapshot, so stale sessions. Hence "roll forward only" past N (owner question 3).

**iOS Safari / home-screen PWA.**
- Storage policy:
  - The home-screen app's domain is exempt from ITP's 7-day script-storage cap ([WebKit tracking prevention](https://webkit.org/tracking-prevention/)).
  - Eviction is per origin, LRU, and skips origins in persistent mode.
  - `persist()` is granted by heuristics such as home-screen use ([WebKit, Updates to Storage Policy](https://webkit.org/blog/14403/updates-to-storage-policy/)).
  - All of that covers IndexedDB and `localStorage` alike, so A changes nothing about eviction.
- iOS kills backgrounded PWAs routinely, so kills are common there. Whether a swipe-away also ends WebKit's network process (where both stores live) is NOT verified. That makes the kill drive on the owner's iPhone mandatory, not optional.
- Trap 281 still applies: the `flutter_secure_storage` plugin mints a new master key when its entry looks missing. After the move, nothing in the E2E path may call that plugin on web. Its `localStorage` entry stays only as part of the frozen snapshot.

**Cost.** [estimate, to be firmed up in the phase-4 plan]

| Where | File | What |
|---|---|---|
| Encryption layer | `services/encryption/idb_kv_web.dart` + stub (new) | open, `getAll`, put/delete/batch on `complete`, durability; ~250 lines |
| Encryption layer | `services/encryption/signal_stores.dart` | `DualStorage` web branch uses the IDB `AsyncKv`; `_openWeb` key store; ~40 lines |
| Encryption layer | `services/encryption/sealed_web_content_kv.dart` | backing seam instead of `SharedPreferences _prefs`, including the pass-through keys (`:525`) and the kid marker (`:354`); ~80 lines |
| Encryption layer | `services/encryption/content_kv.dart`, `content_kv_opener_stub.dart` | the web fallback must not land back on `localStorage`; ~40 lines |
| Encryption layer | `services/encryption/content_key_manager.dart` | wiring only, via the `SecureKv` seam |
| Encryption layer | `services/encryption_service.dart` | the decrypt write batch (W4) only; record paths already go through `ContentKv`; ~40 lines |
| Encryption layer | migration + fence | ~250 lines |
| Outside the layer | `utils/origin_storage_wipe_web.dart:62-67` | add the DB name to `_knownIdbNames` |
| Outside the layer | `services/content_key_canary.dart` | canary target |
| Outside the layer | `utils/secure_store_probe_web.dart` | reads `localStorage` directly (trap 281) |
| Tests | existing `sealed_web_*` / `signal_stores` / reload-race tests | a backend fake |
| Tests | new kill probe (§7) | |

Roughly 12-15 files and 1,000-1,400 lines including tests. That is too large for one PR. Cut it as: fence release → IDB KV + migration behind the fence → decrypt write batch → snapshot deletion.

**Risk to existing users' data.** The migration only copies; the source stays until a later release. The real risks:
- the key/row split (handled by moving keys in the same transaction);
- mixed-version tabs (the fence);
- a WebKit IDB bug on iOS (only the iPhone drive can answer that).

**Rollback.**
- Before N+1: plain.
- After N+1: back to N is safe but E2E is down. Back to before N is unsafe (stale snapshot).

### Option B — ack only after a durable write (ack ordering)

- **Already in place.** The order exists: journal, then ack, then read (`box_inbox.dart:25-36`, `:260-292`). A refused journal write holds the delivery in RAM (`:282-285`).
- **The gap.** "Journal written" means "in the renderer's `localStorage` map". Without Option A, the only way to wait for disk is a sleep longer than Chromium's commit delay. That delay is unbounded, up to minutes after a burst (§1.2). Meanwhile the relay pushes at most 16 unacked blobs per socket and stalls them all (`box_inbox.dart:22-24`). That would be a timer hiding a race: a hotfix by the owner's rule.
- **A separate durable journal in `services/box/` is not proper either.** Its "done" mark would become durable while the plaintext row (still in `localStorage`) is not. A kill would then lose the message silently instead of re-reading it.
- **What B protects** (once A exists, at no extra cost): S4 only.
- **What B can never protect:** S5. The five lost messages were acked after the restart; what they needed was A's session, which had already been exported by the sends (§1.3).

**Cost** with A: 0 lines in `services/box/**`. Without A: not a proper fix.

### Option C — keep `localStorage`, force a commit

- **No primary-source way exists.**
  - The `Storage` IDL has no flush ([HTML](https://html.spec.whatwg.org/multipage/webstorage.html#the-storage-interface)).
  - Chromium commits early only when the last binding drops, at shutdown, or through an internal switch (§1.2).
  - WebKit and Firefox commit on their own timers.
- **Tricks are hotfixes.** Closing all bindings or rewriting big values do not produce a durable point. Worse, more bytes push Chromium's data-rate limiter further out ([storage_area_impl.cc L686-L699](https://github.com/chromium/chromium/blob/281bacc7a4eac2cc71d3661e194bb1995c36e120/components/services/storage/dom_storage/storage_area_impl.cc#L686-L699)).
- **Verdict:** rejected.

### Option D — OPFS, SQLite-in-wasm (drift), Storage Buckets

- **OPFS sync access handles.** They have `flush()`, which "ensures that the contents of the file … contain all the modifications", but only in a `DedicatedWorker` ([File System §2.6.5](https://fs.spec.whatwg.org/#api-filesystemsyncaccesshandle-flush)). The Flutter web app runs on the main thread, so every Signal op would need a worker round trip.
- **drift on web.** It needs COOP/COEP headers or shared workers. Chrome on Android has no shared workers, and the fallback is `unsafeIndexedDb` ([drift web docs](https://drift.simonbinder.eu/platforms/web/)). That means a nginx header change for the whole origin, plus a SQL schema for what is a key-value store today.
- **Storage Buckets.** They take `durability: "strict"` per bucket ([explainer](https://wicg.github.io/storage-buckets/explainer)), but they are Chromium-only, so the Safari PWA would need a second path.
- **Verdict:** none of these beats plain IndexedDB, which every engine ships. Rejected for #329, revisit only if A's measured latency is unacceptable.

## 4. Symptoms × options

| Symptom | A: IDB, writes resolve on `complete` | B alone: ack ordering | C: force `localStorage` commit | D: OPFS / drift / Buckets |
|---|---|---|---|---|
| S1 read marks back | **fixed** | no | impossible | would fix, at higher cost |
| S2 cleared chat back | **fixed** | no | impossible | would fix |
| S3 sent rows red again | **fixed** | no | impossible | would fix |
| S4 acked message gone | **fixed** (existing journal-then-ack order becomes true) | only with a timer (hotfix) | impossible | would fix |
| S5 `DECRYPT_BAD_MAC` after rollback | **fixed** (W1: `encrypt` awaits a durable `storeSession`) | **never** | impossible | would fix |
| Survives power loss / OS crash | yes with `"strict"`, no with `"relaxed"` | — | — | strict buckets / OPFS `flush` |
| Encryption-layer edit | yes (phase-4 gate) | no, but not proper | — | yes, plus infra |

## 5. What must stay unchanged

- **Key names.** Every key name addresses live user data (`CLAUDE.md` §2 Naming): `sig_e2e_<uid>_*`, `flutter.e2e_<uid>_*` (the `flutter.` prefix, `content_kv.dart:114`), `fp_content_key_*`, `fp_sig_key_*`, `fp_content_active_kid_v1`, `fp_sig_active_kid_v1`, `fp_sig_drain_done_v1`, `FlutterSecureStorage`. Option A copies them byte for byte, so the sealed envelopes, kids and drain markers keep working. No family regex (`sealed_web_content_kv.dart:96-98`, `sealed_web_signal_kv.dart:66-72`) changes.
- **Sealing formats** (`fps1:`, `fpsig1:`), the at-rest model, the Web Lock names, and libsignal (`frontend/third_party/libsignal_protocol_dart`).
- **The frozen-layer rule.** Every file in §3's cost table under `services/encryption/**` and `encryption_service.dart` is frozen (program doc §2, line 55). Nothing is built before the owner approves at the phase-4 gate. This study edits no code.
- **Android and iOS native stores.** Not examined (issue body). Android's SQLCipher store already commits through SQLite. Only web is in scope.
- **"Never tell a user to clear site data"** (`CLAUDE.md` §6): the migration must never need it.

## 6. A small proper fix outside the encryption layer?

**None that fixes a symptom.**
- Every outward act already waits for the store's "committed" answer: the ack (`box_inbox.dart:288`), the send (libsignal `:97`), the ✓✓ handling.
- The store's answer is what is false. That answer is produced in `services/encryption/**`.
- Changes in `services/box/**` or `providers/messaging/**` can only add delays (hotfix) or a second store that breaks W4 (§3 Option B).

**One measurement PR could go first with the owner's OK. It is evidence, not a fix.** A rollback detector in `utils/`:
1. At each boot and every N writes, bump a generation counter in both `localStorage` and a tiny strict IDB record. The `fireplace-boot-marker` DB already exists (`origin_storage_wipe_web.dart:62-67`).
2. On boot, an IDB generation ahead of the `localStorage` one means a rollback happened. Record `LS_ROLLBACK {gens, seconds}` durably.

That would give field frequency and the size of the window (desktop vs PWA vs iPhone) before the phase-4 build. It touches no frozen file. Cost: about 80 lines in 2-3 files plus one test.

## 7. Proof on a device (reproducible kill test)

**Automated, the check that fails if the bug class returns.** Add `scripts/verify-web-kill-durability.mjs`, modelled on `scripts/verify-session-lock-probe.mjs`:
1. Launch headless Chromium with a fixed profile dir.
2. Open a tool page that drives the real web KV, through the same seam the app uses: write N generations of a session-sized and a journal-sized record, each awaited.
3. `SIGKILL` the whole process tree 0.5 s after the last awaited write, relaunch on the same profile, read back.
4. Pass = the last awaited generation is present. Run with a 600 KB burst first.

On today's `localStorage` backend this must FAIL (red first). On Option A it must PASS 20 of 20 runs.

**Drive (owner's device rule, `CLAUDE.md` §1).** Staging stack; web A under test; a friend on the test Samsung.
1. A opens a chat with unread messages (S1), clears another chat (S2), sends 3 texts and waits for ✓✓ (S3).
2. The Samsung sends 1 text. A receives it; confirm with `e2eSql` that the relay queue row is gone (S4).
3. Within 2 s of step 2, kill A's browser: Windows `taskkill /F /T /IM chrome.exe`; Android `adb shell am force-stop com.android.chrome`; iPhone: swipe the PWA away.
4. Relaunch A on the same profile. Then the Samsung sends 5 texts (S5).

**Pass:**
- marks and cleared chat hold;
- rows stay ✓✓;
- the received text is present;
- all 5 decrypt, and A's diag has no `DECRYPT_BAD_MAC` and no `SESSION_ARCHIVED_FOR_REBUILD`.

**Runs and baseline.** Repeat at kill delays 0.5 s, 5 s, 30 s and after a photo send (the byte limiter). Run once on master first to record the red baseline. Power-loss durability (`"strict"`) cannot be driven cheaply; it stays a spec claim and is stated as NOT verified.

## 8. Recommendation

1. Build **Option A** in phase 4 as a cut sequence:
   1. the fence release;
   2. the IDB KV, with keys and every sealed and Signal row in one store, writes resolving on `complete`, and the one-transaction migration;
   3. the decrypt write batch (W4);
   4. after drives on Chrome desktop, the Samsung and the iPhone, deletion of the frozen `localStorage` snapshot.
2. Do not build Option B: with A it costs nothing, and without A it is a hotfix. Reject C (impossible) and D (no gain over A).
3. Start the kill probe (§7) now on master. It is read-only tooling, records the red baseline, and later proves A.
4. Optionally pull the rollback detector (§6) forward, outside the frozen layer, to measure field frequency.

### Owner questions (plain words)

1. **May the phase-4 work change how the web app saves its encryption data?** It would move it from the browser's "local storage" to its database (IndexedDB), keeping every saved name. Today a crashed browser can forget the last seconds-to-minutes of changes, which can make the friend's next messages unreadable on that device. This means editing the frozen encryption files. Yes / no / later?
2. **Should saving also survive a power cut or a dead phone battery,** not just a browser crash? It is a little slower per message; we would measure it on the Samsung and iPhone before deciding. Strict everywhere / crash-only / decide after the numbers?
3. **After the switch, may we say "no rollback, only roll forward"?** The release before the switch will refuse to start encryption, which is safe. Builds older than that would read week-old saved state. And may we delete the old local-storage copy one release after the drives pass?
4. **Do you want the small "did the browser roll back?" counter shipped first,** outside the frozen code, so we know how often this happens to real users before we build the fix?

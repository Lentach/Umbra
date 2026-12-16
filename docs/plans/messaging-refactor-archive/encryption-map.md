# Encryption layer map — cryptography vs storage (read-only, HEAD `20abf630`, 2026-12-15)

File aliases used below (all under `frontend/lib/`): `encryption_service.dart` = `services/encryption_service.dart`; `encryption_provider.dart` = `providers/encryption_provider.dart`; `keep_keys.dart` = `providers/encryption/encryption_provider.keep_keys.dart`; `signal_stores.dart` and other bare names = `services/encryption/<name>`; `box*.dart`, `send.dart`, `decrypt.dart`, `first_contact*.dart` = `providers/messaging/messaging_provider.<name>`; `session_cipher.dart` = `frontend/third_party/libsignal_protocol_dart/lib/src/session_cipher.dart`.

## Summary

- **Sizes** (`wc -l`): `encryption_service.dart` 7,254 (class `EncryptionService` 156-7110 = 6,955 lines, 367 members: 96 fields, 17 getters, 253 methods, 1 constructor; 157 public). `encryption_provider.dart` 4,705 (class 65-4656 = 4,592 lines, 322 members: 99 fields, 43 getters, 179 methods, 1 constructor; 191 public) + `keep_keys.dart` 305 (extension `EncryptionKeepKeys` 46-305, 5 methods). `services/encryption/` 21 files, 6,414 lines (844 generated).
- **Service, by lines (member + its leading comments):** cryptography C1–C5 = 3,478 (50.0%, 198 members); message storage C6+C7 = 2,765 (39.8%, 140 members); lifecycle/passcode/plumbing C8–C10 = 710 (10.2%, 29 members); 2 lines are the class braces. C6 alone (1,892) is the largest single concern of the class; C3 identity is second (1,716); C1 sessions is 621 (8.9%).
- **Provider, by lines:** cryptography C1–C5 = 3,336 (72.6%); storage C6+C7 = 491 (10.7%); C8–C10 = 763 (16.6%). All 19 C7 provider members are 1–11-line delegates to the service (65 lines).
- **Vendored library:** only `encryption_service.dart:6`, `signal_stores.dart:5` and `prekey_identity.dart:3` import it inside the layer. 29 service members name a vendored type in their body (C1 10, C2 3, C3 11, C5 5). No C6, C7, C4, C8 or C9 member does. The provider imports no vendored type (`encryption_provider.dart:1-32`).
- **Storage members that touch Signal key storage:** 6 C6 members call `_storage` (legacy plaintext rows in secure storage and wipes), none call a Signal store. No C7 member touches either.
- **Backing stores are separate:** Signal material goes through `DualStorage` (`_storage`); every C6/C7 row and the persisted C1/C3/C4 control rows go through `ContentKv` (`_sharedPrefs`). On web both end in the same localStorage.
- **The seam (section 5): 15 couplings.** Five are enforced inside the service (#1, #2, #12, #13, #14); one of them runs inside the session lock (`decrypt` reads and writes the raw-replay row around the ratchet step, `encryption_service.dart:3535-3562`). The inbound and outbound orders (decrypt → store → read-back → `removeRawReplay`; `saveBoxUnsent` → encrypt → deliver → store → read-back → `dropBoxUnsent`) are enforced only by the messaging library.
- **Callers (LSP, code references, doc-comment references excluded):** the messaging library makes 262 references to provider members and 1 to a service member; `services/box/` makes 0 to either class. 60 provider public members have no non-test caller outside the messaging library (C7 19, C6 12, C4 10, C1 9, C3 9, C2 1). 128 of 157 service public members are called (outside tests) only by the provider file. 23 public members have no non-test code reference at all.
- **Locks:** 7 C1 members run under the per-address session lock (one `_runSessionSerialized` call each); `hasSession` and `hasAnsweredSession` read the session store outside it. 12 other Web Lock names, 9 of them around C6/C7 rows. `saveDecryptedContent`, `removeRawReplay`, `removeDecryptedContent` and `clearDecryptedContentCache` take no cross-context lock.
- **Growth:** service 5,768 → 7,254 (+1,486) and provider 4,052 → 4,705 (+653, +305 in the new part file) between `32dc6cf0` (11-24) and HEAD, in 12 commits. Added service lines by concern: C3 611, C7 356, C5 246, C9 184, C6 134, C1 122, unattributed 102.
- **Open weaknesses re-checked at HEAD:** ENC-01, ENC-02 (structure), ENC-19, ENC-20, the five EC-15 fields, the EC-16 adopt case and "B3 has one layer" are all still present in the code (section 10).
- **Surprises:** (1) `EncryptionProvider.clearAll` (logout, account switch) calls exactly one service member (`releaseRestoreHold`, `encryption_provider.dart:4197`); the service keeps `_userId`, `_initialized` and its stores until the next `initialize` or `clearAllKeys`. (2) `_sessionBuilds` is cleared by account deletion but not by `clearAll`. (3) `getDecryptedContentMany`, which `e2e-invariants.md:27` tells callers to use, has one caller left, inside the service. (4) `EncryptionService.deleteSession` and provider `rawReplayExists` / `sessionRemoteIdentity` have no non-test caller.
- **Limits of this map:** concerns were assigned from each member's signature, doc comment and a mechanical scan of its body (vendored types, store handles); full bodies were read for the members cited by line in sections 3–5 and 10, not for all 694. See `## Not verified`.

## 1. Member inventory (method)

- Source: LSP `textDocument/documentSymbol` for the three files (hierarchical, exact start/end lines), saved as `tools/enc/ds_*.json`, flattened to `tools/enc/inv.tsv`. Counts: 367 + 322 + 5 = 694 members.
- An LSP member range starts at the member's first annotation or signature line and excludes its doc comment. The concern tables therefore carry two numbers: `member lines` (LSP ranges) and `ext lines` (member plus the comments and blank lines since the previous member).
- The full per-member tables are in `## Appendix: member inventory`.
- Rest of each file (outside the class): `encryption_service.dart` 1-155 (155 lines: imports, 6 exception/guard classes, typedefs `WireKey` :149 and `BoxSeenMarks` :154) and 7111-7254 (144 lines: `BoxTombstone` :7114, `PlaintextPurgeResult` :7129, `LocalHistoryWipeResult` :7162, `_WireClaimsScan` :7180, `PeerIdentityVerification` :7195). `encryption_provider.dart` 1-64 (imports, three `kBox*` constants :43/:50/:58, `_DeviceLifeIds` :62) and 4657-4705 (enums `CalmConfirm` :4659, `CarriedListOutcome` :4673, `IdentityRestoreStage` :4690, `IdentityRestoreFailure` :4705). `keep_keys.dart` 1-45 (`KeepKeysResult` :6).

## 2. Concerns

Concern codes: C1 Signal sessions; C2 pre-keys, bundles, key upload; C3 identity, trust, anchors, key change, verification; C4 device lists, devices, pins; C5 recovery phrase, device link, restore, provisioning, reset ceremony; C6 message record store; C7 box state store; C8 key wrapping, passcode; C9 lifecycle; C10a other: injected wiring (`_emit`, the service handle), the `DualStorage` field and its test seam, diagnostics; C10b other: the content-store handle and its readers (`_prefs`, `_sharedPrefs`, `contentKv`, `_rawRecord`, `_recordKeys`, `_authoritativeSnapshot`, the two test seams), which C3, C4, C6 and C7 all use.


### `EncryptionService` — class span `frontend/lib/services/encryption_service.dart:156-7110` = 6955 lines

| concern | what | members | public | fields/props/methods | member lines | ext lines | share of class (ext) |
|---|---|---|---|---|---|---|---|
| C1 | Signal sessions | 32 | 14 | 8/1/23 | 445 | 621 | 8.9% |
| C2 | pre-keys, bundles, key upload | 13 | 4 | 6/0/7 | 143 | 183 | 2.6% |
| C3 | identity, trust, anchors, key change, verification | 105 | 50 | 30/8/67 | 1206 | 1716 | 24.7% |
| C4 | device lists, devices, pins | 22 | 11 | 4/4/14 | 185 | 273 | 3.9% |
| C5 | recovery phrase, link, restore, provisioning, reset ceremony | 26 | 15 | 4/0/22 | 514 | 685 | 9.8% |
| C6 | message record store | 80 | 30 | 22/0/58 | 1379 | 1892 | 27.2% |
| C7 | box state store | 60 | 24 | 16/0/44 | 665 | 873 | 12.6% |
| C8 | key wrapping, passcode, content key | 1 | 1 | 0/0/1 | 17 | 39 | 0.6% |
| C9 | lifecycle | 15 | 4 | 2/2/11 | 433 | 538 | 7.7% |
| C10a | other: injected wiring, Signal-key backend seam, diagnostics | 2 | 1 | 1/0/1 | 6 | 20 | 0.3% |
| C10b | other: content-store handle shared by C3/C4/C6/C7 | 11 | 3 | 3/2/6 | 45 | 113 | 1.6% |
| **sum** | | 367 | 157 | | 5038 | 6953 | 100.0% |

Reconciliation: 6953 (ext lines of 367 members) + 1 (class header line 156) + 1 (closing brace line 7110) = 6955 = 6955. Member lines alone: 5038; the remainder 1917 = 1915 lines of doc comments and blank lines between members + 2.

### `EncryptionProvider` — class span `frontend/lib/providers/encryption_provider.dart:65-4656` = 4592 lines

| concern | what | members | public | fields/props/methods | member lines | ext lines | share of class (ext) |
|---|---|---|---|---|---|---|---|
| C1 | Signal sessions | 19 | 14 | 3/0/16 | 312 | 408 | 8.9% |
| C2 | pre-keys, bundles, key upload | 19 | 8 | 4/2/13 | 268 | 349 | 7.6% |
| C3 | identity, trust, anchors, key change, verification | 51 | 38 | 10/13/28 | 487 | 729 | 15.9% |
| C4 | device lists, devices, pins | 69 | 32 | 31/8/30 | 575 | 879 | 19.1% |
| C5 | recovery phrase, link, restore, provisioning, reset ceremony | 88 | 44 | 35/19/34 | 668 | 971 | 21.1% |
| C6 | message record store | 25 | 20 | 4/0/21 | 284 | 388 | 8.4% |
| C7 | box state store | 19 | 19 | 0/0/19 | 65 | 103 | 2.2% |
| C8 | key wrapping, passcode, content key | 5 | 4 | 3/0/2 | 26 | 57 | 1.2% |
| C9 | lifecycle | 20 | 11 | 6/1/13 | 521 | 591 | 12.9% |
| C10a | other: injected wiring, Signal-key backend seam, diagnostics | 7 | 1 | 3/0/4 | 83 | 115 | 2.5% |
| **sum** | | 322 | 191 | | 3289 | 4590 | 100.0% |

Reconciliation: 4590 (ext lines of 322 members) + 1 (class header line 65) + 1 (closing brace line 4656) = 4592 = 4592. Member lines alone: 3289; the remainder 1303 = 1301 lines of doc comments and blank lines between members + 2.

### `EncryptionKeepKeys (extension, part file)` — class span `frontend/lib/providers/encryption/encryption_provider.keep_keys.dart:46-305` = 260 lines

| concern | what | members | public | fields/props/methods | member lines | ext lines | share of class (ext) |
|---|---|---|---|---|---|---|---|
| C5 | recovery phrase, link, restore, provisioning, reset ceremony | 5 | 4 | 0/0/5 | 226 | 258 | 99.2% |
| **sum** | | 5 | 4 | | 226 | 258 | 99.2% |

Reconciliation: 258 (ext lines of 5 members) + 1 (class header line 46) + 1 (closing brace line 305) = 260 = 260. Member lines alone: 226; the remainder 34 = 32 lines of doc comments and blank lines between members + 2.

Classification notes (one concern per member; where a member spans two, the larger part decided):
- `_pendingSessionRebuilds` and its 9 members (`encryption_service.dart:1705-1798`) are C1 (rebuild intents) although they only read and write a `ContentKv` row.
- `clearAllKeys` (`:6825`) and `_wipeAccountNamespace` (`:2487`) are C9; both delete Signal material and content rows in one body (section 5).
- `revokeForPasscodeLock` (`:6925`) is the only C8 member of the service; key wrapping itself lives in `content_key_wrap.dart` and `content_key_manager.dart`.
- `_discardResidueAndMint` (`:2323`) is C3 (identity mint decided by the server guard); `_mintForCompletedReset` (`:2255`) and `disposeMismatchedMaterialForReset` (`:2290`) are C5 (reset ceremony).
- Provider `ensureSession` (`encryption_provider.dart:599`) is C1; it also fetches the bundle (C2).
- The decrypt-side raw replay (`_saveRawDecryptedContent` `:4222`, `_loadRawDecryptedContent` `:4258`, `removeRawReplay` `:6958`, `_pruneRawDecryptedContent` `:6972`, `rawReplayExists` `:6334`) is C6.

### Vendored library touch, per concern (service)

Method: for every method/getter body, comments stripped, count names of vendored types (`SessionCipher`, `SessionBuilder`, `SignalProtocolAddress`, `PreKeyBundle`, `IdentityKey`, `IdentityKeyPair`, `PreKeySignalMessage`, `SignalMessage`, `Curve`, `generate*`, `*Exception` of the library, …) and references to `_sessionStore`, `_identityStore`, `_preKeyStore`, `_signedPreKeyStore`, `_cipherSessionStore`, `_storage`.

| concern | service members | with vendored-library types in body | with Signal-store / `_storage` refs | examples (`encryption_service.dart:line`) |
|---|---|---|---|---|
| C1 | 24 | 10 | 10 | `_buildSessionSerialized`:3255, `_decryptSerialized`:3565, `debugWrapSessionStore`:355 |
| C2 | 7 | 3 | 4 | `_generateKeys`:3138, `_generateMorePreKeysLocked`:3619, `_preKeyToUploadFormat`:4189 |
| C3 | 75 | 11 | 24 | `_signedPreKeyVerifies`:945, `debugSavePeerIdentity`:3925, `_autoAcceptUnverified`:796 |
| C4 | 18 | 0 | 3 | `_readMaterialStamp`:4145, `confirmMaterialDeviceId`:4157, `clearMaterialDeviceStamp`:4181 |
| C5 | 22 | 5 | 12 | `adoptProvisionedIdentity`:2579, `adoptRestoredIdentity`:2963, `identityKeyPairForLinking`:2799 |
| C6 | 58 | 0 | 6 | `clearDecryptedContentCache`:4679, `_legacyDecryptedContentFallback`:4598, `removeDecryptedContent`:4817 |
| C7 | 44 | 0 | 0 |  |
| C8 | 1 | 0 | 1 | `revokeForPasscodeLock`:6925 |
| C9 | 13 | 0 | 6 | `_buildStores`:2018, `_initialize`:2073, `_wipeAccountNamespace`:2487 |
| C10a | 1 | 0 | 1 | `debugSetDualStorage`:192 |
| C10b | 8 | 0 | 0 |  |

- C6 members with `_storage` calls: `_legacyDecryptedContentFallback` (`encryption_service.dart:4600`), `clearDecryptedContentCache` (`:4766`, `:4769`), `removeDecryptedContent` (`:4879`), `_scanWireClaims` (`:5169`), `_pruneDecryptedContentCache` (`:7053`), `_cachedContentKeys` (`:7105`). All six address plaintext rows an older build kept in secure storage (doc `:4587`: "Legacy plaintext-cache fallback for entries written by older app versions").
- Provider and part file: 0 members reference a vendored type (script result; import list `encryption_provider.dart:1-32` has no `libsignal_protocol_dart`).

### `services/encryption/**` (21 files, 6,414 lines) by role

Assigned from each file's header comment and class names (bodies not read):

| role | files (lines) | lines | share |
|---|---|---|---|
| Signal key stores and their web sealing | `signal_stores.dart` 1,095; `sealed_web_signal_kv.dart` 527; `sealed_sig_envelope.dart` 85; `prekey_identity.dart` 174 | 1,881 | 29.3% |
| cross-context lock | `session_cross_context_lock.dart` 37; `_stub.dart` 18; `_web.dart` 152 | 207 | 3.2% |
| content store (backs C6/C7 and the control rows) | `content_kv.dart` 180; `content_kv_opener_io.dart` 166; `content_kv_opener_stub.dart` 94; `native_content_store.dart` 779; `content_db.dart` 282; `content_db.g.dart` 844 (generated, not mapped); `record_db.dart` 143; `sealed_web_content_kv.dart` 702; `sealed_web_envelope.dart` 68 | 3,258 | 50.8% |
| voice-note cache sealing | `audio_reseal.dart` 140; `sealed_audio_codec.dart` 154 | 294 | 4.6% |
| content keys and passcode wrap (C8) | `content_key_manager.dart` 273; `content_key_wrap.dart` 435; `content_sealer.dart` 66 | 774 | 12.1% |

## 3. State

Reset paths (read this session):
- **Logout:** `connection_provider.lifecycle.dart:165-168` calls provider `clearAll()` then `forgetPreviousDeviceLife()`. `clearAll` (`encryption_provider.dart:4171-4240`) and the helpers it calls contain one `_encryptionService.` call, `releaseRestoreHold()` (`:4197`); it resets no other service state. Separately, the messaging library's sign-out sweeps the unsent rows through the provider (`messaging_provider.dart:1163`, `clearBoxUnsent`).
- **Account switch:** `connection_provider.dart:355-361` (`isReconnect` false) calls provider `clearAll()`. The service resets on the NEXT `initialize(userId)`: the block `if (_userId != userId)` at `encryption_service.dart:2086-2097` runs `_forgetAccountRam()` (`:2535-2549`, 13 fields) and clears `_keysForUpload`, `needsKeyUpload`, `_pendingLedgerIds`, `_cachedContentEstimate`; `_buildStores(p)` (`:2101`) replaces the four Signal stores.
- **`clearAllKeys`** (`encryption_service.dart:6825-6902`), reached from provider `clearEncryptionKeys` (`encryption_provider.dart:4550-4562`; callers `settings_screen.dart:184`, `main.dart:323`): deletes both stores' `e2e_<uid>_` rows, then resets `_initialized`, `needsKeyUpload`, `_keysForUpload`, `_userId`, `_ownReplacedWhileLocked`, `_ownReplacedFromServerHeld`, `_ownAlarmLoaded`, `_prefs`, `_prefsOpening` (`:6889-6897`). It does not call `_forgetAccountRam`.
- **Passcode re-lock** (not an account change): service `:6925-6941`, provider `:4255-4268`.

Field × concern matrix. `read in` / `written in` count source lines per concern of the enclosing member (regex over the class file and the part file; assignment, `++`, `??=`, and collection mutators count as writes; aliases are not followed). `account-switch / clear reset` lists the reset member and line; `NO` = no write found in any of: service `_forgetAccountRam`, the switch block, `clearAllKeys`; provider `clearAll` and the helpers it calls, `clearEncryptionKeys`, `forgetPreviousDeviceLife`. The label names the member that resets the field: a provider row that shows only `clearEncryptionKeys` is NOT reset by logout or account switch. Two service rows marked `NO` by the script are refined by hand in the next table (`_releaseLinkHold`, `identityMinted`).


### Fields of `EncryptionService` (96)

| field | declaration | line | own concern | read in | written in | account-switch / clear reset | other reset |
|---|---|---|---|---|---|---|---|
| `_preKeyBatchSize` | `static const int _preKeyBatchSize = 100;` | 170 | C2 | C2:3 | - | n/a (const/final) | - |
| `_initialPreKeyBatchSize` | `static const int _initialPreKeyBatchSize = 20;` | 173 | C2 | C2:3 C5:4 | - | n/a (const/final) | - |
| `_deviceId` | `static const int _deviceId = 1;` | 174 | C1 | C1:7 C3:1 | - | n/a (const/final) | - |
| `_storage` | `DualStorage _storage = DualStorage( FlutterSecureStorage(webOptions: c` | 183 | C10a | C2:6 C3:3 C4:3 C5:27 C6:7 C8:1 C9:18 | C10a:1 | NO | - |
| `_identityStore` | `late SecureIdentityKeyStore _identityStore;` | 196 | C3 | C1:3 C2:3 C3:33 C5:6 C8:1 C9:1 | C9:1 | NO | loader _buildStores:2019 |
| `_preKeyStore` | `late SecurePreKeyStore _preKeyStore;` | 197 | C2 | C1:3 C2:2 C5:2 | C9:1 | NO | loader _buildStores:2043 |
| `_signedPreKeyStore` | `late SecureSignedPreKeyStore _signedPreKeyStore;` | 198 | C2 | C1:3 C2:2 C5:2 | C9:1 | NO | loader _buildStores:2044 |
| `_sessionStore` | `late SecureSessionStore _sessionStore;` | 199 | C1 | C1:4 C9:1 | C9:1 | NO | loader _buildStores:2045 |
| `_cipherSessionStore` | `late SessionStore _cipherSessionStore;` | 210 | C1 | C1:6 | C1:1 C9:1 | NO | loader _buildStores:2046 |
| `_initialized` | `bool _initialized = false;` | 212 | C9 | C1:3 C2:1 C3:16 C5:3 C8:1 C9:1 | C3:1 C5:7 C8:1 C9:2 | clearAllKeys:6889 | revokeForPasscodeLock:6933, loader _initialize:2173 |
| `_userId` | `int? _userId;` | 215 | C9 | C1:2 C2:3 C3:12 C4:4 C5:3 C6:30 C7:14 C9:4 | C5:2 C9:2 | _initialize-acct-switch:2098, clearAllKeys:6892 | loader _initialize:2098 |
| `_prefs` | `ContentKv? _prefs;` | 236 | C10b | C10b:1 C8:1 | C10b:3 C8:1 C9:1 | clearAllKeys:6896 | revokeForPasscodeLock:6928 |
| `_prefsOpening` | `Future<ContentKv>? _prefsOpening;` | 237 | C10b | C10b:1 | C10b:4 C8:1 C9:1 | clearAllKeys:6897 | revokeForPasscodeLock:6929 |
| `_kvOpener` | `Future<ContentKv> Function()? _kvOpener;` | 293 | C10b | C10b:1 | C10b:1 | NO | - |
| `_decryptedContentCacheLimit` | `final int _decryptedContentCacheLimit;` | 341 | C6 | C6:4 | C9:1 | NO | - |
| `_sessionCrossContextLock` | `final SessionCrossContextLockRunner _sessionCrossContextLock;` | 342 | C1 | C1:1 C2:1 C5:2 C6:7 C7:5 | C9:1 | NO | - |
| `_scanSkippedDiagRecorded` | `bool _scanSkippedDiagRecorded = false;` | 348 | C6 | C6:1 | C6:1 | NO | - |
| `needsKeyUpload` | `bool needsKeyUpload = false;` | 360 | C2 | - | C3:1 C5:7 C8:1 C9:3 | _initialize-acct-switch:2091, clearAllKeys:6890 | revokeForPasscodeLock:6935, loader _initialize:2091, loader _initialize:2172 |
| `identityMinted` | `bool identityMinted = false;` | 365 | C3 | - | C3:1 | NO | - |
| `_keysForUpload` | `Map<String, dynamic>? _keysForUpload;` | 368 | C2 | C2:1 C5:1 C9:1 | C2:1 C5:6 C8:1 C9:2 | _initialize-acct-switch:2090, clearAllKeys:6891 | revokeForPasscodeLock:6934, loader _initialize:2090 |
| `_provisionalIdentityAdopted` | `bool _provisionalIdentityAdopted = false;` | 373 | C5 | C5:3 C9:1 | C5:4 | NO | - |
| `_releaseLinkHold` | `void Function()? _releaseLinkHold;` | 378 | C5 | C5:1 | C5:3 | NO | - |
| `_holdLink` | `final CrossContextLockHolder _holdLink;` | 379 | C5 | C5:2 | C9:1 | NO | - |
| `_runLinkLockIfAvailable` | `final CrossContextTryLockRunner _runLinkLockIfAvailable;` | 380 | C5 | C9:1 | C9:1 | NO | - |
| `_peersWithChangedIdentity` | `final Set<int> _peersWithChangedIdentity = <int>{};` | 402 | C3 | C3:4 | C3:9 C9:2 | _forgetAccountRam:2536 | loader _loadIdentityChanged:1685, loader _buildStores:2025 |
| `_peersRefusedIdentity` | `final Set<int> _peersRefusedIdentity = <int>{};` | 413 | C3 | C3:1 | C3:3 C9:1 | _forgetAccountRam:2541 | - |
| `_peersHeldForIdentity` | `final Set<int> _peersHeldForIdentity = <int>{};` | 420 | C3 | C3:2 | C3:5 C9:1 | _forgetAccountRam:2542 | - |
| `_identityChangedCap` | `static const int _identityChangedCap = 200;` | 423 | C3 | C3:4 | - | n/a (const/final) | - |
| `onPeerIdentityChanged` | `void Function(int peerId)? onPeerIdentityChanged;` | 429 | C3 | C3:13 C9:1 | - | NO | - |
| `keyChangeWarnings` | `bool Function() keyChangeWarnings = () => false;` | 434 | C3 | C3:5 | - | NO | - |
| `_peerKeyChangeNotes` | `final Map<int, String> _peerKeyChangeNotes = <int, String>{};` | 441 | C3 | C3:3 | C3:4 C9:1 | _forgetAccountRam:2537 | loader _loadKeyChangeNotes:998 |
| `_keyChangeLog` | `final Map<int, List<int>> _keyChangeLog = <int, List<int>>{};` | 456 | C3 | C3:7 | C3:6 C9:1 | _forgetAccountRam:2538 | loader _loadKeyChangeLog:688 |
| `_keyChangeLogPerPeer` | `static const int _keyChangeLogPerPeer = 50;` | 460 | C3 | C3:4 | - | n/a (const/final) | - |
| `_keyChangeLogHead` | `static const int _keyChangeLogHead = 5;` | 461 | C3 | C3:4 | - | n/a (const/final) | - |
| `_peerVerified` | `final Map<int, String> _peerVerified = <int, String>{};` | 474 | C3 | C3:2 | C3:5 C9:1 | _forgetAccountRam:2539 | loader _loadPeerVerified:607, loader _loadPeerVerified:609 |
| `onPeerAutoAccepted` | `void Function(int peerId, int deviceId)? onPeerAutoAccepted;` | 482 | C3 | C3:1 | - | NO | - |
| `knownAddressesOf` | `Set<int> Function(int peerId)? knownAddressesOf;` | 487 | C3 | C3:1 | - | NO | - |
| `onBeforeAnchorMoves` | `onBeforeAnchorMoves;` | 497 | C3 | C3:1 | - | NO | - |
| `onAccountAnchorPinned` | `void Function(int peerId, String identityBase64)? onAccountAnchorPinne` | 502 | C3 | C9:1 | - | NO | - |
| `debugBeforeAutoAcceptSwap` | `Future<void> Function()? debugBeforeAutoAcceptSwap;` | 507 | C3 | C3:1 | - | NO | - |
| `debugAfterAutoAcceptDecision` | `Future<void> Function()? debugAfterAutoAcceptDecision;` | 512 | C3 | C3:1 | - | NO | - |
| `_peerVerifiedUnreadable` | `bool _peerVerifiedUnreadable = false;` | 592 | C3 | C3:6 | C3:2 C9:1 | _forgetAccountRam:2540 | loader _loadPeerVerified:611, loader _loadPeerVerified:613 |
| `_peersCalmHeld` | `final Set<int> _peersCalmHeld = <int>{};` | 888 | C3 | C3:1 | C3:5 C9:1 | _forgetAccountRam:2543 | - |
| `_ownIdentityReplacedAt` | `String? _ownIdentityReplacedAt;` | 1325 | C3 | C3:6 | C3:3 | NO | loader _loadOwnIdentityReplaced:1596 |
| `onOwnIdentityReplaced` | `void Function()? onOwnIdentityReplaced;` | 1329 | C3 | C3:2 | - | NO | - |
| `_ownIdentityReplacedSeenAt` | `String? _ownIdentityReplacedSeenAt;` | 1341 | C3 | C3:2 | C3:2 | NO | loader _loadOwnIdentityReplaced:1597 |
| `_ownPublishUnacknowledged` | `bool _ownPublishUnacknowledged = false;` | 1350 | C3 | C3:2 | C3:3 | NO | loader _loadOwnIdentityReplaced:1602 |
| `_ownIdentitySince` | `DateTime? _ownIdentitySince;` | 1362 | C3 | C3:3 | C3:3 | NO | loader _loadOwnIdentityReplaced:1593, loader _loadOwnIdentityReplaced:1605 |
| `_maxServerInstantSkew` | `static const Duration _maxServerInstantSkew = Duration(days: 1);` | 1370 | C3 | C3:1 | - | n/a (const/final) | - |
| `_ownReplacedWhileLocked` | `String? _ownReplacedWhileLocked;` | 1394 | C3 | C3:2 | C3:2 C9:1 | clearAllKeys:6893 | loader _loadOwnIdentityReplaced:1610 |
| `_ownAlarmLoaded` | `bool _ownAlarmLoaded = false;` | 1401 | C3 | C3:1 | C3:1 C9:2 | clearAllKeys:6895 | loader initialize:2060 |
| `_ownReplacedFromServerHeld` | `({String occurredAt, String? replacedTo})? _ownReplacedFromServerHeld;` | 1404 | C3 | C3:2 | C3:2 C9:1 | clearAllKeys:6894 | - |
| `_pendingSessionRebuilds` | `final Set<String> _pendingSessionRebuilds = <String>{};` | 1705 | C1 | C1:2 | C1:4 C3:1 C9:1 | _forgetAccountRam:2544 | loader _loadSessionRebuilds:1796 |
| `_sessionRebuildCap` | `static const int _sessionRebuildCap = 200;` | 1707 | C1 | C1:2 | - | n/a (const/final) | - |
| `_deviceListPins` | `final Map<int, int> _deviceListPins = {};` | 1809 | C4 | C4:4 | C4:2 C9:1 | _forgetAccountRam:2545 | loader _loadDeviceListPins:1895 |
| `_peerDeviceLists` | `final Map<int, Map<String, dynamic>?> _peerDeviceLists = {};` | 1910 | C4 | C3:2 C4:4 | C4:3 C9:1 | _forgetAccountRam:2546 | loader _loadPeerDeviceLists:1990, loader _loadPeerDeviceLists:1992 |
| `_boxListsReadyAtMs` | `int? _boxListsReadyAtMs;` | 1911 | C4 | C4:2 | C4:2 C9:1 | _forgetAccountRam:2547 | loader _loadPeerDeviceLists:1996 |
| `_announcedOwnList` | `({int version, List<int> live})? _announcedOwnList;` | 1912 | C4 | C4:2 | C4:2 C9:1 | _forgetAccountRam:2548 | loader _loadPeerDeviceLists:2001 |
| `_sessionTails` | `final Map<(int, int), Future<void>> _sessionTails = {};` | 3401 | C1 | C1:1 C9:1 | C1:1 | NO | - |
| `_encryptInFlight` | `final Map<(int, int), int> _encryptInFlight = {};` | 3447 | C1 | C1:2 | C1:3 | NO | - |
| `_metaConversationId` | `static const String _metaConversationId = PlaintextRecordCodec.convers` | 4289 | C6 | C6:6 | - | n/a (const/final) | - |
| `_metaSavedAt` | `static const String _metaSavedAt = PlaintextRecordCodec.savedAtKey;` | 4291 | C6 | C6:3 | - | n/a (const/final) | - |
| `_metaCreatedAt` | `static const String _metaCreatedAt = PlaintextRecordCodec.createdAtKey` | 4292 | C6 | C6:3 | - | n/a (const/final) | - |
| `_metaExpiresAt` | `static const String _metaExpiresAt = PlaintextRecordCodec.expiresAtKey` | 4293 | C6 | C6:5 | - | n/a (const/final) | - |
| `_metaDisappearAfter` | `static const String _metaDisappearAfter = PlaintextRecordCodec.disappe` | 4294 | C6 | C6:3 | - | n/a (const/final) | - |
| `_metaWireId` | `static const String _metaWireId = PlaintextRecordCodec.wireIdKey;` | 4296 | C6 | C6:5 | - | n/a (const/final) | - |
| `_metaWireSender` | `static const String _metaWireSender = PlaintextRecordCodec.wireSenderK` | 4297 | C6 | C6:4 | - | n/a (const/final) | - |
| `placeholderContents` | `static const Set<String> placeholderContents = <String>{ '[encrypted]'` | 4308 | C6 | C6:3 | - | n/a (const/final) | - |
| `_decryptedSaveTails` | `final Map<String, Future<void>> _decryptedSaveTails = {};` | 4381 | C6 | C6:3 | C6:2 | NO | - |
| `retentionWindow` | `static const Duration retentionWindow = Duration(days: 30);` | 4908 | C6 | C6:1 | - | n/a (const/final) | - |
| `_wireClaims` | `({int userId, Map<WireKey, Set<int>> claims})? _wireClaims;` | 5084 | C6 | C6:2 | C6:2 | NO | forgetWireClaims:5091 |
| `_wireScan` | `_WireClaimsScan? _wireScan;` | 5085 | C6 | C6:3 | C6:3 | NO | forgetWireClaims:5092 |
| `_boxTombstoneCap` | `static const int _boxTombstoneCap = 5000;` | 5203 | C7 | C7:1 | - | n/a (const/final) | - |
| `_boxTombstoneLife` | `static const Duration _boxTombstoneLife = Duration(days: 30);` | 5204 | C7 | C7:3 | - | n/a (const/final) | - |
| `_boxSeenCap` | `static const int _boxSeenCap = 5000;` | 5369 | C7 | C7:1 | - | n/a (const/final) | - |
| `_boxSeenTail` | `Future<void> _boxSeenTail = Future<void>.value();` | 5420 | C7 | C7:1 | C7:1 | NO | - |
| `_boxOwedCap` | `static const int _boxOwedCap = 5000;` | 5490 | C7 | C7:1 | - | n/a (const/final) | - |
| `_boxOwedPending` | `final Map<int, Map<int, Map<String, int>>> _boxOwedPending = {};` | 5511 | C7 | - | C7:2 | NO | - |
| `_boxOwedBatch` | `final Map<int, Future<void>> _boxOwedBatch = {};` | 5512 | C7 | - | C7:2 | NO | - |
| `_boxOwedTail` | `Future<void> _boxOwedTail = Future<void>.value();` | 5566 | C7 | C7:2 | C7:1 | NO | - |
| `_parkedBoxActionCap` | `static const int _parkedBoxActionCap = 5000;` | 5644 | C7 | C7:1 | - | n/a (const/final) | - |
| `_parkedReceivedKey` | `static const String _parkedReceivedKey = 'r';` | 5651 | C7 | C7:3 | - | n/a (const/final) | - |
| `_parkedTail` | `Future<void> _parkedTail = Future<void>.value();` | 5768 | C7 | C7:1 | C7:1 | NO | - |
| `boxUnsentCap` | `static const int boxUnsentCap = 200;` | 5831 | C7 | C7:1 | - | n/a (const/final) | - |
| `_boxUnsentLife` | `static const Duration _boxUnsentLife = Duration(days: 30);` | 5833 | C7 | C7:1 | - | n/a (const/final) | - |
| `boxUnsentWaitingKey` | `static const String boxUnsentWaitingKey = 'q';` | 5908 | C7 | C7:3 | - | n/a (const/final) | - |
| `boxUnsentQueuedAtKey` | `static const String boxUnsentQueuedAtKey = 'qa';` | 5909 | C7 | C7:2 | - | n/a (const/final) | - |
| `_boxUnsentTail` | `Future<void> _boxUnsentTail = Future<void>.value();` | 6007 | C7 | C7:1 | C7:1 | NO | - |
| `_retiredCap` | `static const int _retiredCap = 5000;` | 6071 | C6 | C6:2 | - | n/a (const/final) | - |
| `_ledgerCap` | `static const int _ledgerCap = 3000;` | 6148 | C6 | C6:4 | - | n/a (const/final) | - |
| `_pendingLedgerIds` | `final Set<int> _pendingLedgerIds = <int>{};` | 6161 | C6 | C6:5 | C6:3 C9:1 | _initialize-acct-switch:2094 | loader _initialize:2094 |
| `_ledgerFlushThreshold` | `static const int _ledgerFlushThreshold = 32;` | 6165 | C6 | C6:1 | - | n/a (const/final) | - |
| `_purgeBacklogCap` | `static const int _purgeBacklogCap = 2000;` | 6543 | C6 | C6:4 | - | n/a (const/final) | - |
| `_pendingSendTtl` | `static const Duration _pendingSendTtl = Duration(hours: 72);` | 6774 | C6 | C6:1 | - | n/a (const/final) | - |
| `_rawDecryptedContentCacheLimit` | `static const int _rawDecryptedContentCacheLimit = 40;` | 6950 | C6 | C6:2 | - | n/a (const/final) | - |
| `_cachedContentEstimate` | `int? _cachedContentEstimate;` | 7003 | C6 | C6:2 | C6:5 C9:1 | _initialize-acct-switch:2096 | clearDecryptedContentCache:4782, removeDecryptedContent:4890, loader _initialize:2096 |

### Fields of `EncryptionProvider` (99)

| field | declaration | line | own concern | read in | written in | account-switch / clear reset | other reset |
|---|---|---|---|---|---|---|---|
| `_revoker` | `final E2eLockRevoker _revoker = E2eLockRevoker.instance;` | 110 | C8 | C9:3 | - | NO | - |
| `_backupCodec` | `final IdentityBackupCodec _backupCodec;` | 115 | C5 | C5:2 | C9:1 | NO | - |
| `_dakStore` | `final DakStore _dakStore;` | 118 | C5 | C5:1 | C9:1 | NO | - |
| `_clock` | `final DateTime Function() _clock;` | 122 | C4 | C3:1 C4:3 | C9:1 | NO | - |
| `_encryptionService` | `final EncryptionService _encryptionService;` | 130 | C10a | C1:13 C2:4 C3:40 C4:18 C5:16 C6:35 C7:19 C8:1 C9:19 | C9:1 | NO | - |
| `_e2eInitialized` | `bool _e2eInitialized = false;` | 136 | C9 | C1:4 C3:1 C4:5 C5:5 C8:2 C9:5 | C4:1 C5:1 C8:1 C9:9 | clearAll:4174, clearEncryptionKeys:4556 | revokeForPasscodeLock:4258, onConnect:4119, loader onConnect:4119 |
| `_pendingPreKeyFetches` | `final Map<(int, int), Completer<Map<String, dynamic>>> _pendingPreKeyF` | 137 | C2 | C1:1 C2:1 C9:1 | C1:2 C2:3 C9:2 | clearEncryptionKeys:4557, _cancelPendingFetches:4642 | - |
| `_sessionBuilds` | `final Map<(int, int), Future<void>> _sessionBuilds = {};` | 146 | C1 | C1:3 | C1:4 C2:2 C9:1 | clearEncryptionKeys:4558 | - |
| `_pendingIdentityProbes` | `_pendingIdentityProbes = {};` | 156 | C3 | C2:2 C9:1 | C2:3 C9:2 | clearEncryptionKeys:4559, _cancelPendingFetches:4648 | - |
| `_generatingMoreKeys` | `bool _generatingMoreKeys = false;` | 157 | C2 | C2:2 | C2:2 C8:1 C9:2 | clearAll:4175 | revokeForPasscodeLock:4259, onConnect:4122, loader onConnect:4122 |
| `_forceSessionRebuild` | `final Set<(int, int)> _forceSessionRebuild = {};` | 161 | C1 | C1:1 | C1:6 C5:1 C8:1 C9:3 | clearAll:4178 | revokeForPasscodeLock:4261, onConnect:4121, loader onConnect:4121 |
| `_decryptedContentCache` | `final Map<int, MessageModel> _decryptedContentCache = {};` | 165 | C6 | C6:1 | C5:1 C6:3 C8:1 C9:2 | clearAll:4177 | revokeForPasscodeLock:4260, onConnect:4120, loader onConnect:4120 |
| `_emit` | `void Function(String event, dynamic data)? _emit;` | 168 | C10a | C1:2 C2:4 C3:1 C4:1 C5:10 C9:1 | C10a:1 | NO | - |
| `_currentUserId` | `int? _currentUserId;` | 170 | C9 | C1:2 C3:2 C4:12 C5:5 C8:1 C9:2 | C9:3 | clearAll:4176 | onConnect:4136, loader onConnect:4136 |
| `onE2EReady` | `void Function()? onE2EReady;` | 173 | C9 | C9:1 | - | NO | - |
| `onDeviceListInvalidated` | `void Function(int userId)? onDeviceListInvalidated;` | 180 | C4 | C4:1 | - | NO | - |
| `onBoxMediaDestroyed` | `void Function(List<String> boxMediaUrls)? onBoxMediaDestroyed;` | 187 | C6 | C6:1 | - | NO | - |
| `_identityIncomplete` | `bool _identityIncomplete = false;` | 218 | C3 | C3:1 C5:1 | C5:2 C9:4 | clearAll:4193 | onConnect:4129, loader onConnect:4129 |
| `_keepKeysPending` | `bool _keepKeysPending = false;` | 228 | C5 | C5:5 | C5:2 C9:3 | clearAll:4194 | onConnect:4130, loader onConnect:4130 |
| `_mintWithoutWords` | `bool _mintWithoutWords = false;` | 231 | C5 | C9:1 | C5:2 C9:2 | clearAll:4195 | onConnect:4131, loader onConnect:4131 |
| `_keepKeysBusy` | `bool _keepKeysBusy = false;` | 235 | C5 | C5:3 C9:1 | C5:3 C9:2 | clearAll:4196 | onConnect:4132, loader onConnect:4132 |
| `_owedEnrolment` | `({int deviceId, int version})? _owedEnrolment;` | 242 | C5 | C5:1 | C5:3 C9:2 | clearAll:4198 | onConnect:4134, loader onConnect:4134 |
| `_identityCheckUnavailable` | `bool _identityCheckUnavailable = false;` | 251 | C3 | C3:2 | C3:1 C9:1 | clearAll:4199 | - |
| `onHeldFramesReleased` | `FutureOr<void> Function(int peerId)? onHeldFramesReleased;` | 287 | C3 | C3:2 | - | NO | - |
| `onAnchorMoved` | `void Function(int peerId)? onAnchorMoved;` | 292 | C3 | C3:1 C4:1 | - | NO | - |
| `_calmConfirming` | `final Set<int> _calmConfirming = <int>{};` | 326 | C3 | C9:1 | C3:2 | NO | - |
| `_deviceListCache` | `final DeviceListCache _deviceListCache = DeviceListCache();` | 901 | C4 | C3:1 C4:6 C9:5 | C5:1 C9:2 | clearAll:4204 | onConnect:4143, loader onConnect:4143 |
| `_pendingDeviceListFetches` | `final Map<int, Completer<Map<String, dynamic>?>> _pendingDeviceListFet` | 907 | C4 | C4:2 C9:1 | C4:3 C9:1 | _cancelPendingFetches:4654 | - |
| `_ownDeviceId` | `int _ownDeviceId = 1;` | 913 | C4 | C4:1 C5:2 C9:2 | C4:1 C9:1 | clearAll:4186 | - |
| `_ownDeviceIdConfirmed` | `bool _ownDeviceIdConfirmed = false;` | 926 | C4 | C4:1 C9:1 | C4:1 C9:2 | clearAll:4187 | onConnect:4117, loader onConnect:4117 |
| `_deviceMaterialMismatch` | `bool _deviceMaterialMismatch = false;` | 950 | C4 | C2:2 C4:1 C5:3 C9:1 | C4:1 C5:2 C9:4 | clearAll:4188 | onConnect:4123, loader onConnect:4123 |
| `storedSessionDeviceId` | `Future<int?> Function() storedSessionDeviceId = () => AuthTokenStore()` | 968 | C4 | C4:1 | - | NO | - |
| `_previousLife` | `({int userId, bool stale})? _previousLife;` | 1003 | C4 | C4:4 | C4:2 | forgetPreviousDeviceLife:1126 | - |
| `_previousLifeCheck` | `Future<void>? _previousLifeCheck;` | 1004 | C4 | - | C4:2 | NO | - |
| `kIdentityVerdictWait` | `static const Duration kIdentityVerdictWait = Duration(seconds: 20);` | 1021 | C4 | C4:1 | - | n/a (const/final) | - |
| `_keylessBootFor` | `int? _keylessBootFor;` | 1022 | C4 | C4:2 | C4:2 C9:1 | forgetPreviousDeviceLife:1127 | - |
| `_identityVerdictWaitSpent` | `bool _identityVerdictWaitSpent = false;` | 1023 | C4 | C4:1 | C4:2 | NO | - |
| `_identityVerdictTimer` | `Timer? _identityVerdictTimer;` | 1024 | C4 | C9:2 | C4:4 C9:2 | forgetPreviousDeviceLife:1128 | dispose:4597 |
| `onPreviousDeviceLife` | `void Function()? onPreviousDeviceLife;` | 1091 | C4 | C4:1 | - | NO | - |
| `onFreshDeviceLife` | `Future<void> Function()? onFreshDeviceLife;` | 1137 | C5 | C5:1 | - | NO | - |
| `_carriedLookupSpent` | `final Set<int> _carriedLookupSpent = {};` | 1224 | C4 | - | C4:2 | _forgetFriendLookups:1322 | - |
| `_relookupOwed` | `final Map<int, bool> _relookupOwed = {};` | 1231 | C4 | C4:1 | C4:6 | _forgetFriendLookups:1324 | - |
| `_relookupAt` | `final Map<int, DateTime> _relookupAt = {};` | 1235 | C4 | C4:1 | C4:2 | _forgetFriendLookups:1325 | - |
| `_relookups` | `final Map<int, int> _relookups = {};` | 1236 | C4 | C4:2 | C4:2 | _forgetFriendLookups:1326 | - |
| `_lookupFailures` | `final Map<int, int> _lookupFailures = {};` | 1240 | C4 | C4:2 | C4:4 | _forgetFriendLookups:1327 | - |
| `_servedIdentity` | `final Map<int, ({String identity, DateTime at})> _servedIdentity = {};` | 1245 | C4 | C3:2 | C4:2 | _forgetFriendLookups:1328 | - |
| `keepsDeviceListFor` | `bool Function(int userId)? keepsDeviceListFor;` | 1334 | C4 | C4:1 | - | NO | - |
| `isBoxOnlyPeer` | `bool Function(int userId)? isBoxOnlyPeer;` | 1341 | C4 | C1:2 C2:1 C3:1 C4:1 | - | NO | - |
| `listsByHandle` | `bool Function(int userId)? listsByHandle;` | 1349 | C4 | C4:1 | - | NO | - |
| `servedBundleFor` | `Map<String, dynamic>? Function(int userId, int deviceId)? servedBundle` | 1359 | C4 | C1:1 C3:1 | - | NO | - |
| `lookupBoxPeerList` | `Future<Map<String, dynamic>?> Function(int userId)? lookupBoxPeerList;` | 1365 | C4 | C4:1 | - | NO | - |
| `_boxListLookups` | `final Map<int, Future<Map<String, dynamic>?>> _boxListLookups = {};` | 1367 | C4 | C4:1 | C4:2 | NO | - |
| `_boxGapSince` | `DateTime? _boxGapSince;` | 1475 | C4 | C4:3 | C4:2 C9:1 | NO | - |
| `_serverVerifiedAt` | `final Map<int, DateTime> _serverVerifiedAt = {};` | 1478 | C4 | C4:1 | C4:2 C9:1 | NO | - |
| `_boxListsStampedAt` | `DateTime? _boxListsStampedAt;` | 1480 | C4 | C4:1 | C4:1 | NO | - |
| `_boxListLookupSpent` | `final Set<int> _boxListLookupSpent = {};` | 1762 | C4 | C4:1 | C4:3 | _forgetFriendLookups:1323 | - |
| `_lastSweepFoundNothing` | `bool _lastSweepFoundNothing = false;` | 1889 | C6 | C6:1 | C6:2 | NO | - |
| `_sweepDiagIdCap` | `static const int _sweepDiagIdCap = 30;` | 1895 | C6 | C6:3 | - | n/a (const/final) | - |
| `_bootMarkersProbed` | `static bool _bootMarkersProbed = false;` | 2307 | C10a | C10a:1 | C10a:1 | NO | - |
| `_e2eInitInFlight` | `Future<void>? _e2eInitInFlight;` | 2414 | C9 | C9:1 | C9:2 | NO | - |
| `_initEpoch` | `int _initEpoch = 0;` | 2417 | C9 | C3:4 C4:2 C9:4 | C8:1 C9:2 | clearAll:4173 | revokeForPasscodeLock:4257, onConnect:4135, loader onConnect:4135 |
| `_e2eInitInFlightEpoch` | `int _e2eInitInFlightEpoch = 0;` | 2418 | C9 | C9:1 | C9:1 | NO | - |
| `_pendingOneTimePreKeyUpload` | `Map<String, dynamic>? _pendingOneTimePreKeyUpload;` | 2755 | C2 | C2:2 | C2:3 | _dropStashedOneTimePreKeyUpload:2793 | - |
| `_restoreStage` | `IdentityRestoreStage _restoreStage = IdentityRestoreStage.idle;` | 2810 | C5 | C5:7 | C5:2 | _resetRestoreMachine:2859 | - |
| `_restoreFailure` | `IdentityRestoreFailure? _restoreFailure;` | 2811 | C5 | C5:1 | C5:3 | _resetRestoreMachine:2857 | - |
| `_restoreAdopted` | `bool _restoreAdopted = false;` | 2817 | C5 | C5:1 | C5:3 | _resetRestoreMachine:2858 | - |
| `sessionRebuildPeers` | `List<int> Function()? sessionRebuildPeers;` | 2830 | C1 | C1:1 | - | NO | - |
| `_pendingIdentityBackupAnswer` | `Completer<Map<String, dynamic>>? _pendingIdentityBackupAnswer;` | 2832 | C5 | C5:1 | C5:2 | NO | - |
| `_pendingLockNonce` | `Completer<String>? _pendingLockNonce;` | 2833 | C5 | C5:1 | C5:2 | NO | - |
| `_pendingRestoreUploadAck` | `Completer<Map<String, dynamic>>? _pendingRestoreUploadAck;` | 2834 | C5 | C5:1 | C5:5 | NO | - |
| `_pendingDeviceListUpdateAck` | `Completer<Map<String, dynamic>>? _pendingDeviceListUpdateAck;` | 2835 | C5 | C5:1 | C5:2 | NO | - |
| `_identityUploadLocked` | `bool _identityUploadLocked = false;` | 3244 | C3 | C3:1 C5:1 | C2:2 C9:2 | clearAll:4192 | onConnect:4127, loader onConnect:4127 |
| `_identityResetDeadline` | `DateTime? _identityResetDeadline;` | 3293 | C5 | C5:3 | C5:4 C9:1 | clearAll:4229 | loader _hydrateIdentityResetState:3879, loader _hydrateIdentityResetState:3900 |
| `_identityResetShortened` | `bool _identityResetShortened = false;` | 3294 | C5 | C5:2 | C5:3 C9:1 | clearAll:4230 | loader _hydrateIdentityResetState:3880 |
| `_identityResetRequestStatus` | `String? _identityResetRequestStatus;` | 3295 | C5 | C5:4 | C5:4 C9:1 | clearAll:4232 | - |
| `_identityResetCompleted` | `bool _identityResetCompleted = false;` | 3312 | C5 | C5:3 | C5:4 C9:1 | clearAll:4231 | loader _hydrateIdentityResetState:3881, loader _hydrateIdentityResetState:3901 |
| `_identityResetAnswerTimeout` | `Timer? _identityResetAnswerTimeout;` | 3325 | C5 | - | C5:5 C9:4 | clearAll:4233 | dispose:4605 |
| `_identityResetAnswerWindow` | `static const Duration _identityResetAnswerWindow = Duration(seconds: 6` | 3326 | C5 | C5:1 | - | n/a (const/final) | - |
| `_identityResetRefreshTimer` | `Timer? _identityResetRefreshTimer;` | 3344 | C5 | - | C5:3 C9:2 | _syncIdentityResetRefresh:3351 | dispose:4607 |
| `_identityResetRefreshPeriod` | `static const Duration _identityResetRefreshPeriod = Duration(minutes: ` | 3345 | C5 | C5:1 | - | n/a (const/final) | - |
| `identityResetNoAnswerStatus` | `static const String identityResetNoAnswerStatus = 'no_answer';` | 3363 | C5 | C5:1 | - | n/a (const/final) | - |
| `identityResetPhraseTooNewStatus` | `static const String identityResetPhraseTooNewStatus = 'phrase_too_new'` | 3372 | C5 | C5:1 | - | n/a (const/final) | - |
| `_pendingRecoveryPhrase` | `String? _pendingRecoveryPhrase;` | 3446 | C5 | C5:1 | C5:2 | _dropPendingRecoveryPhrase:3477 | - |
| `_pendingRecoveryPhraseTimer` | `Timer? _pendingRecoveryPhraseTimer;` | 3447 | C5 | - | C5:4 | _dropPendingRecoveryPhrase:3475 | - |
| `_pendingRecoveryPhraseWindow` | `static const Duration _pendingRecoveryPhraseWindow = Duration(seconds:` | 3454 | C5 | C5:1 | - | n/a (const/final) | - |
| `onRecoveryPhraseEnrolled` | `void Function(String phrase)? onRecoveryPhraseEnrolled;` | 3484 | C5 | C5:2 | - | NO | - |
| `_recoveryKeySetResult` | `bool? _recoveryKeySetResult;` | 3542 | C5 | C5:4 | C5:2 | NO | - |
| `_hasIdentityBackup` | `bool? _hasIdentityBackup;` | 3550 | C5 | C3:1 C5:1 | C3:1 C5:2 C9:1 | clearAll:4210 | loader onOwnKeyBundleStatus:3802 |
| `_hasRecoveryPhrase` | `bool? _hasRecoveryPhrase;` | 3557 | C5 | C3:1 C5:1 | C3:1 C5:2 C9:1 | clearAll:4211 | loader onOwnKeyBundleStatus:3809 |
| `_accountLocked` | `bool? _accountLocked;` | 3566 | C5 | C3:1 C5:3 | C3:1 C5:1 C9:1 | clearAll:4213 | loader onOwnKeyBundleStatus:3788 |
| `_lockStatusWaiters` | `final List<Completer<bool?>> _lockStatusWaiters = <Completer<bool?>>[]` | 3593 | C5 | C5:2 | C5:3 | _answerLockStatusWaiters:3598 | - |
| `_ownBundleAcked` | `bool _ownBundleAcked = false;` | 3611 | C3 | C2:1 C3:1 | C2:1 C9:1 | clearAll:4216 | - |
| `_ownBundleExists` | `bool? _ownBundleExists;` | 3612 | C3 | C3:2 | C3:1 C9:1 | clearAll:4218 | loader onOwnKeyBundleStatus:3796 |
| `_ownIdentityConfirmed` | `bool _ownIdentityConfirmed = false;` | 3624 | C3 | C2:1 C3:1 | C2:2 C3:1 C9:2 | clearAll:4217 | - |
| `_recoveryKeyLegacy` | `bool? _recoveryKeyLegacy;` | 3631 | C5 | C3:1 C5:1 | C3:1 C5:2 C9:1 | clearAll:4212 | loader onOwnKeyBundleStatus:3816 |
| `_spendingCompletedReset` | `bool _spendingCompletedReset = false;` | 3910 | C5 | C5:1 | C5:4 | NO | - |
| `_pendingOwnBundleCheck` | `Completer<ServerIdentityGuard?>? _pendingOwnBundleCheck;` | 3974 | C2 | C3:3 | C3:2 | NO | - |
| `onPasscodeLockRevoke` | `void Function()? onPasscodeLockRevoke;` | 4275 | C8 | C8:1 | - | NO | - |
| `onPasscodeLockRestore` | `Future<void> Function()? onPasscodeLockRestore;` | 4276 | C8 | C8:1 | - | NO | - |

### Fields NOT reset by logout / account switch / `clearAllKeys`

Constants, constructor-injected `final` fields and wiring callbacks (set once by the owner of the object) are left out; they are in the tables above with `NO` or `n/a`.

**`EncryptionService`**

| field | line | what happens instead | deliberate? (evidence) |
|---|---|---|---|
| `_sessionTails` | 3401 | only ever assigned (`:3437`); no `remove`/`clear` anywhere (`rg _sessionTails`: 2468, 3432, 3437) | no comment says so; ENC-19, section 10 |
| `_encryptInFlight` | 3447 | entry removed when its count reaches 0 (`:3488-3494`) | self-cleaning |
| `_decryptedSaveTails` | 4381 | key includes the user id (`:4357`); entry removed on completion (`:4372-4376`) | self-cleaning, per-account key |
| `_boxSeenTail`, `_boxOwedTail`, `_parkedTail`, `_boxUnsentTail` | 5420, 5566, 5768, 6007 | one future chain per process, shared by all accounts | comments describe them as write queues (`:5418-5419`, `:5564-5565`, `:5764-5767`); nothing about accounts |
| `_boxOwedPending`, `_boxOwedBatch` | 5511, 5512 | keyed by account id | comment `:5507` "per account" |
| `_wireClaims`, `_wireScan` | 5084, 5085 | carry `userId`; a cache of another account is ignored (`:5059`, `:5063`, `:5076`) | guarded in code |
| `_ownIdentityReplacedAt`, `_ownIdentityReplacedSeenAt`, `_ownPublishUnacknowledged` | 1325, 1341, 1350 | assigned by `_loadOwnIdentityReplaced` on every `_initialize` (`:1596-1603`, called `:2108`), inside a `try` whose `catch` is empty (`:1606`): a failing store read keeps the previous account's values | not shown; EC-15 |
| `_ownIdentitySince` | 1362 | set to null before the read (`:1593`) | yes: comment `:1591-1592` "Reset first: a failed read must not leave the previous account's boundary hiding this account's rows" |
| `_provisionalIdentityAdopted` | 373 | true at `:2649`; false at `:2727`, `:2764`, `:2791` only | not shown; EC-15 |
| `_releaseLinkHold` | 378 | released by `_releaseLinkLock` (`:386-390`); logout reaches it through `releaseRestoreHold` only when `_provisionalIdentityAdopted` is false (`:2913-2915`) | conditional by code |
| `identityMinted` | 365 | set `:2369`; cleared by the provider's `takeIdentityMinted` (`encryption_provider.dart:204-208`) when the box asks | consume-once by comment `:362-364`; no account reset |
| `_scanSkippedDiagRecorded` | 348 | set `:6496`, never cleared | comment `:344` "Per-session dedupe" |
| `_initialized`, `_userId`, `_prefs`, `_prefsOpening` | 212, 215, 236, 237 | reset by `clearAllKeys` (`:6889-6897`) and (first, third, fourth) by the passcode revoke; NOT by logout. `_userId` is reassigned at `:2098`, `:2641`, `:3054` | comment `:2078-2085`: the service "is a process singleton reused across logins"; per-account state is cleared "only when the account CHANGES" |
| `_identityStore`, `_preKeyStore`, `_signedPreKeyStore`, `_sessionStore`, `_cipherSessionStore` | 196-199, 210 | rebuilt by `_buildStores` on every `_initialize` (`:2019-2046`); between logout and the next init they still point at the previous account's prefix | not stated |

**`EncryptionProvider`**

| field | line | what happens instead | deliberate? (evidence) |
|---|---|---|---|
| `_sessionBuilds` | 146 | cleared in `clearEncryptionKeys` (`:4558`) and per address (`:2297`, `:2301`); NOT in `clearAll` or `_cancelPendingFetches` (`:4636-4655`); entries remove themselves when the build completes (`:648-655`, `:669-676`) | not stated |
| `_pendingOwnBundleCheck` | 3974 | written only in `_checkServerIdentity` (`:3986`, `:4004`); not in `_cancelPendingFetches` | not stated |
| `_pendingIdentityBackupAnswer`, `_pendingLockNonce`, `_pendingRestoreUploadAck`, `_pendingDeviceListUpdateAck` | 2832-2835 | written only by their own request/answer members; `_resetRestoreMachine` (`:2856-2860`) resets `_restoreFailure`, `_restoreAdopted`, `_restoreStage` only | not stated |
| `_recoveryKeySetResult` | 3542 | written at `:3636` and `:3654` only | not stated |
| `_spendingCompletedReset` | 3910 | in-flight latch (`:3924-3940`) | not stated |
| `_boxListsStampedAt` | 1480 | written only at `:1519` | not stated |
| `_boxGapSince`, `_serverVerifiedAt` | 1475, 1478 | reset at the end of every successful init (`:2517-2518`), not in `clearAll` | comment `:2515-2516` |
| `_boxListLookups` | 1367 | in-flight map, entry removed at `:1733` | self-cleaning |
| `_calmConfirming` | 326 | added `:374`, removed in `finally` `:393` | self-cleaning |
| `_previousLifeCheck` | 1004 | in-flight future (`:1030`, `:1041`) | self-cleaning |
| `_identityVerdictWaitSpent` | 1023 | reset when a new wait starts (`:1049`); `forgetPreviousDeviceLife` (`:1125-1130`) clears `_previousLife`, `_keylessBootFor` and the timer, not this flag | not stated |
| `_lastSweepFoundNothing` | 1889 | diag dedupe (`:1923`, `:1928`) | comment `:1886-1888` |
| `_e2eInitInFlight`, `_e2eInitInFlightEpoch` | 2414, 2418 | not cleared; `clearAll` bumps `_initEpoch` (`:4173`) and a superseded run stops (`:2425-2430`) | yes: comment `:2426-2429` |
| `_bootMarkersProbed` (static) | 2307 | once per process | yes: comment `:2306` "Logged once per app run" |

## 4. Locks

| lock | where | what it serializes | scope |
|---|---|---|---|
| `_sessionTails` + `_runSessionSerialized` | `encryption_service.dart:3401`, `:3426-3439` | every mutation of one `(peerId, deviceId)` session record: a per-address future chain, then the Web Lock `fireplace-e2e-session-<uid>-<peer>[-d<device>]` (`:3411-3419`) | chain: this Dart heap; Web Lock: the origin (all tabs) |
| `_encryptInFlight` | `:3447`, `:3460-3495` | nothing; an overlap counter that records `ENCRYPT_OVERLAP` (`:3462-3468`) | diagnostics |
| `_sessionBuilds` | `encryption_provider.dart:146`, `:644-676` | one fetch-and-build per address; a second `ensureSession` caller joins it | this Dart heap |
| cross-context Web Lock | `session_cross_context_lock.dart:17-37`, `_web.dart:9-58` (`navigator.locks.request`), `_stub.dart:3-18` (pass-through) | whatever name it is given | origin on web; none off web (`_stub.dart:1-2`) |
| `_decryptedSaveTails` | `encryption_service.dart:4381`, `:4357-4376` | saves of ONE record key, in call order | this Dart heap only (comment `:4379-4380`: another tab "is not covered here") |
| `_boxSeenTail`, `_boxOwedTail`, `_parkedTail`, `_boxUnsentTail` | `:5420`, `:5566`, `:5768`, `:6007` | read-modify-writes of one C7 row family, each followed by its own Web Lock (`:5425`, `:5571`, `:5772`, `:6011`) | heap chain + origin lock |
| identity pending-slot chain `_serializePending` | `signal_stores.dart:765` (callers `:608`, `:638`, `:680`, `:737`, `:801`, `:852`, `:891`) | writers of one peer's pending-identity slot and anchor | this Dart heap (comment `:755-760`) |
| sealed web stores' open lock | `sealed_web_content_kv.dart:157`, `sealed_web_signal_kv.dart:165`, per-row drain `:424` | the open-time migration of each sealed store | origin |
| native rotation quiesce `_sealedWritesIdle` | `native_content_store.dart:538`, `:617`, `:672` | key rotation waits for in-flight sealed writes | process |
| per-sender read chain `_decryptChainBySender` | `messaging_provider.dart:418`, `:864-880` (outside the layer) | whole inbound reads (decrypt + store) of one sender | this Dart heap; cleared at `:1143` |

Lock call sites in `EncryptionService` (script over the class body):

| lock call | line | enclosing member | concern | lock name |
|---|---|---|---|---|
| `_runLinkLockIfAvailable` | 2133 | `_initialize` | C9 | `_linkLockName` |
| `_sessionCrossContextLock` | 2256 | `_mintForCompletedReset` | C5 | `fireplace-e2e-reset-mint-$userId` |
| `_sessionCrossContextLock` | 2297 | `disposeMismatchedMaterialForReset` | C5 | `fireplace-e2e-reset-mint-$userId` |
| `_holdLink` | 2654 | `adoptProvisionedIdentity` | C5 | `_linkLockName` |
| `_holdLink` | 2882 | `markRestoreUnsettled` | C5 | `_linkLockName` |
| `_runSessionSerialized` | 3212 | `deleteSession` | C1 | `_sessionLockName(peer, device)` |
| `_runSessionSerialized` | 3242 | `buildSession` | C1 | `_sessionLockName(peer, device)` |
| `_sessionCrossContextLock` | 3435 | `_runSessionSerialized` | C1 | `_sessionLockName(peer, device)` |
| `_runSessionSerialized` | 3471 | `encrypt` | C1 | `_sessionLockName(peer, device)` |
| `_runSessionSerialized` | 3535 | `decrypt` | C1 | `_sessionLockName(peer, device)` |
| `_sessionCrossContextLock` | 3613 | `generateMorePreKeys` | C2 | `fireplace-e2e-prekeys-$uid` |
| `_runSessionSerialized` | 3982 | `preKeyWouldReplaceSession` | C1 | `_sessionLockName(peer, device)` |
| `_runSessionSerialized` | 4007 | `preKeyFromNewIdentitySession` | C1 | `_sessionLockName(peer, device)` |
| `_runSessionSerialized` | 4050 | `sessionRemoteIdentity` | C1 | `_sessionLockName(peer, device)` |
| `_sessionCrossContextLock` | 4230 | `_saveRawDecryptedContent` | C6 | `fireplace-e2e-raw-replay-$userId` |
| `_sessionCrossContextLock` | 5281 | `_writeBoxTombstones` | C7 | `fireplace-e2e-boxdel-$userId` |
| `_sessionCrossContextLock` | 5425 | `_boxSeenWrite` | C7 | `fireplace-e2e-boxseen-$userId` |
| `_sessionCrossContextLock` | 5571 | `_boxOwedWrite` | C7 | `fireplace-e2e-boxowed-$userId` |
| `_sessionCrossContextLock` | 5772 | `_parkedWrite` | C7 | `fireplace-e2e-boxact-$userId` |
| `_sessionCrossContextLock` | 6011 | `_boxUnsentWrite` | C7 | `fireplace-e2e-boxunsent-$userId` |
| `_sessionCrossContextLock` | 6094 | `markRetired` | C6 | `fireplace-e2e-retired-$userId` |
| `_sessionCrossContextLock` | 6186 | `flushDecryptedLedger` | C6 | `fireplace-e2e-ledger-$userId` |
| `_sessionCrossContextLock` | 6294 | `forgetDecryptedMany` | C6 | `fireplace-e2e-ledger-$userId` |
| `_sessionCrossContextLock` | 6576 | `enqueuePurge` | C6 | `_purgeBacklogLockName` |
| `_sessionCrossContextLock` | 6660 | `amnestyUnstampedPurgeObligations` | C6 | `_purgeBacklogLockName` |
| `_sessionCrossContextLock` | 6721 | `resolvePurged` | C6 | `_purgeBacklogLockName` |

**Under the session lock (C1):** `deleteSession` (`:3212`), `buildSession` → `_buildSessionSerialized` (`:3242`), `encrypt` → `_encryptSerialized` including the `admit` identity comparison (`:3471-3483`), `decrypt` → `_loadRawDecryptedContent`, `_decryptSerialized`, `_saveRawDecryptedContent`, `_remoteIdentityOf` (`:3535-3562`), `preKeyWouldReplaceSession` (`:3982`), `preKeyFromNewIdentitySession` (`:4007`), `sessionRemoteIdentity` (`:4050`).

**C1 members NOT under it:** `hasSession` (`:3187-3190`, `containsSession` only), `hasAnsweredSession` (`:3198-3203`, `containsSession` + `loadSession`), the rebuild-intent members (`:1714-1798`, a `ContentKv` row). Session rows are also deleted outside the lock by `_wipeSignalMaterial` (`:2430-2460`) and `_wipeAccountNamespace` (`:2487-2532`), which first await `_drainSessionOps()` (`:2431`, `:2488`), and by `clearAllKeys` (`:6837-6843`), which does not (`rg "_drainSessionOps\(\)"`: 2431, 2467, 2488).

**Storage members and locks:** under a named Web Lock: `_saveRawDecryptedContent` (`fireplace-e2e-raw-replay-<uid>`, taken INSIDE the session lock), `_writeBoxTombstones`, `_boxSeenWrite`, `_boxOwedWrite`, `_parkedWrite`, `_boxUnsentWrite`, `markRetired`, `flushDecryptedLedger`, `forgetDecryptedMany`, `enqueuePurge`, `amnestyUnstampedPurgeObligations`, `resolvePurged`. With no cross-context lock: `saveDecryptedContent` / `_saveDecryptedContent` (heap chain per key only), `removeRawReplay` (`:6958-6965`), `_loadRawDecryptedContent` when called from `decrypt` (it runs inside the session lock but takes no raw-replay lock, `:4258-4275`), `removeDecryptedContent`, `clearDecryptedContentCache`, `_pruneDecryptedContentCache` (no `_sessionCrossContextLock(` call between `:4231` and `:5281`).

**Other locks in the class:** `fireplace-e2e-prekeys-<uid>` around `generateMorePreKeys` (`:3613`, C2); `fireplace-e2e-reset-mint-<uid>` (`:2256`, `:2297`, C5); the link hold `fireplace-e2e-link-<uid>` (`:384`), held at `:2654` and `:2882`, probed with `ifAvailable` in `_initialize` (`:2133`).

`_sessionTails` is keyed `(peerId, deviceId)` with no account id (`:3401`, `:3431`); the lock name contains the account (`:3417-3418`) and throws `StateError` when `_userId` is null (`:3412-3415`).

## 5. The seam: where storage (C6/C7) and the ratchet (C1) are coupled

`enforced by`: **service** = one member of `EncryptionService` contains both halves; **caller** = the order exists only in the messaging library.

| # | coupling | members and order (`path:line`) | what the code/doc says breaks if separated or reordered | enforced by |
|---|---|---|---|---|
| 1 | raw replay around the ratchet step | `decrypt` (`encryption_service.dart:3528`): inside `_runSessionSerialized` (`:3535`), when `messageId != null`: `_loadRawDecryptedContent` (`:3543`, hit returns without touching the ratchet `:3544-3549`) → `_decryptSerialized` (`:3553-3557`) → `_saveRawDecryptedContent` (`:3558-3560`) | comment `:4217-4221`: the decrypt "consumes a one-shot ratchet key before the provider can parse and persist the envelope"; the row is written "while still holding the cross-context session lock" and "closes both the multi-engine duplicate and post-decrypt app-termination windows". `e2e-invariants.md:27`: a cache miss = "live decrypt of a consumed ciphertext = real `DuplicateMessage`" | service |
| 2 | a failed raw-replay write does not fail the decrypt | `_saveRawDecryptedContent` returns after recording `DECRYPT_RAW_PERSIST_FAILED` (`:4242-4246`, `:4251-4255`); `decrypt` returns the plaintext regardless (`:3561`) | then the only copy of the plaintext is the caller's RAM until it stores the record (see #4) | service |
| 3 | a stored record short-circuits the ratchet | `_readBox`: `recordExists(msg.id) == true` → finished, no decrypt (`box.dart:140`); same in `box_relay.dart:286` | comment `box.dart:139`: "Stored by an earlier offer whose journal update did not land: done" | caller |
| 4 | inbound: decrypt → store → read-back → finished | `_readBox` calls `enc.decrypt(..., messageId: msg.id)` (`box.dart:226-232`) → `_storeBoxMessage` (`box_store.dart:308`): `_persistDecryptedContent` (`:315`, which calls `saveDecryptedContent`, `decrypt.dart:321`) → `recordExists` (`:316`) → returns true only when stored (`:337-347`), else keeps the message in `_boxUnsaved` (`:323`) and returns false (`:349-350`) | comment `box_store.dart:298-301`: true "only once the record is PROVEN on disk (read back from the store, not the write's word — the save path swallows a refused commit): the entry leaves the journal only then, because its ciphertext's ratchet key is already spent". `e2e-invariants.md:75` | caller |
| 5 | raw-replay row dropped only after "finished" | `_consumeBox`: `if (finished) removeRawReplay(msg.id)` (`box.dart:115`); same shape in `box_friend_read.dart:22`, `box_sibling_read.dart:13`, `first_contact_accept.dart:115` | doc `encryption_service.dart:6955-6957`: called "once a box message's plaintext record is PROVEN stored: from then on the record, not the replay row, answers for it". `e2e-invariants.md:75`: every finished entry "drops its replay row (`removeRawReplay`; it holds plaintext)" | caller |
| 6 | shown-but-unstored message is never decrypted twice | `_readBox` first checks `_boxUnsaved[msg.id]` and only stores (`box.dart:127-136`); sibling path `box_sibling_read.dart:22-30` | comment `box.dart:125-126`: "only the store is owed, never a second decrypt or a second display" | caller (RAM state of the messaging library) |
| 7 | whole inbound read is ordered per sender | every read is wrapped in `_runDecryptSerialized` (`box.dart:42`, `:51`, `:87`; `box_relay.dart:246`; `first_contact_accept.dart:168`; definition `messaging_provider.dart:864-880`) | `encryption_service.dart:3523-3527`: "The provider's per-sender decrypt chain orders the higher-level cache/persist side effects; THIS lock is the ratchet-record guard". `messaging_provider.dart:862-863`: "no call site may drop the wrap" | caller |
| 8 | outbound: keep unsent → encrypt → deliver → store → read-back → drop unsent | `_keepBoxUnsent` (`send.dart:879`, conditional on `conversationId != null && waitingRecord == null` `:878`) → `saveBoxUnsent` (`box_local_rows.dart:161`) → `_boxRoute` (`send.dart:916`) → `_sendOverBox` (`box_send.dart:286`): `_sealBoxFrames` (`:334`, `enc.encrypt` at `:557`) → `nextLocalId` (`:367`) → `_deliverBoxFrames` (`:375`) → `_persistDecryptedContent` of the sent row (`:465`) → `recordExists` (`:470`) → `dropBoxUnsent` (`:474`); when the read-back fails the unsent row is kept (`:475-480`) | `e2e-invariants.md:78`: "Written BEFORE `_boxRoute`… dropped once a peer device took a frame AND our sent record is PROVEN stored". Comment `box_send.dart:476-478`: kept so "after a restart it comes back red; its retry reuses the wire id". `e2e-invariants.md:48`: "a sender cannot decrypt its own ciphertext, so its plaintext lived only in the local cache" | caller |
| 9 | owed receipt only for a stored (or already held) message | `_owedBoxDelivered` after `stored` (`box_store.dart:339`), and on the tombstone and duplicate exits (`:262`, `:272`); it calls `oweBoxDelivered` unawaited (`box_receipts.dart:115`) | comment `encryption_service.dart:5564-5565`: "a lost entry costs a tick, never a message" | caller |
| 10 | duplicate and tombstone reads decide the fate of an already-decrypted frame | after the decrypt, `wireHeldByOther` (`box_store.dart:265`): null → not finished (`:266`); true → duplicate, finished (`:267-274`) | the ratchet key is spent at this point; "not finished" relies on #1's replay row or `_boxUnsaved` at the next offer (inference from #1, #4, #6; no comment states it) | caller |
| 11 | identity judged before the ratchet moves (C3 × C1) | `friendFrameIdentity` (`box.dart:196`) → `foreign` returns `_holdForeign` without decrypt (`:214-221`) → otherwise `decrypt` (`:226`). Same call order by line in `box_friend_read.dart:85`→`:122`, `first_contact_receive.dart:109`→`:121`, `first_contact_accept.dart:158`→`:170`; siblings: `carriesOwnIdentity` `box_sibling_read.dart:47`→`:98` | comment `box.dart:172-173`: "Judged BEFORE the decrypt, which moves the session and erases the evidence"; `:189-190`: "NEVER decrypted before its key is confirmed". `e2e-invariants.md:33` | caller (section 10, B3) |
| 12 | wipes wait for session work | `_wipeSignalMaterial` (`encryption_service.dart:2431`) and `_wipeAccountNamespace` (`:2488`) await `_drainSessionOps` before listing the store | comment `:2462-2466`: a mutation "that stored after the listing would resurrect a record of the life being wiped, and the wipe would still report PROVEN". Test `test/services/encryption_service_wipe_race_test.dart:72` (title names ENC-08; body not read) | service |
| 13 | one member wipes key material and message rows | `_wipeAccountNamespace`: secure storage (`:2498-2509`), content store (`:2510-2521`), material stamp last (`:2522-2528`). `clearAllKeys`: Signal keys (`:6837-6843`), content rows (`:6857-6865`) | doc `:2482-2486`: the stamp "goes LAST and only after a proven wipe, so a wipe that stops part-way still reads as a previous life" | service |
| 14 | "delete all local history" also clears box state and the key-change log | `clearDecryptedContentCache` (`:4679`): sweeps `_decrypted_`, `_decrypt_raw_v1_`, `_pendsend_v1_` (`:4724-4726`), `_boxunsent_v1_` (`:4727`), parked actions through `_parkedWrite` (`:4731`), owed receipts through `_boxOwedWrite` (`:4733`), then `forgetKeyChangeLog()` (`:4735`, a C3 member) | comments `:4728-4730` (a park in flight "cannot write the row back after the sweep"), `:4732`, `:4734` | service |
| 15 | storage size bounds protect Signal writes on web | `_pruneDecryptedContentCache` (`:7005-7083`) with the limit injected at `:158`; the caller drops link-preview thumbnails on web (`decrypt.dart:313-318`) | comment `:6996-6998`: at the localStorage quota "the first casualty is not this cache, it is `WebSignalKvStore.write` failing to persist session and identity records". `e2e-invariants.md:8` | service + caller |

Other shared state between the two halves:
- **`_userId`.** Set by the Signal init (`encryption_service.dart:2098`) and by the two adopts (`:2641`, `:3054`). C6 members derive their keys from it and return early when it is null (`saveDecryptedContent` `:4355-4356`, `removeRawReplay` `:6959-6960`, `markBoxChatSeen` `:5402-5403`). The C7 unsent/owed members take the account as a parameter instead (`saveBoxUnsent(int userId, …)` `:5841-5846`).
- **Stale-account guards** in storage members: `_staleAccount(forUser)` at `:4824`, `:5268`, `:6091`, `:6293`, `:6520`, `:6571`, `:6630`, `:6720`; `_saveDecryptedContent` re-checks `_userId != userId` (`:4395`).
- **Record guards inside `_saveDecryptedContent`:** a keyless write never replaces a record holding `mediaKey` (`:4419`); a placeholder never replaces real content (`:4432-4439`). `e2e-invariants.md:19`: "persisted decrypted content is the surviving copy of `mediaKey`/`mediaIv`".
- **Passcode revoke** drops the content-store handle and the in-RAM identity in one member (`:6925-6941`) and keeps `_pendingLedgerIds` on purpose (comment `:6936-6939`).

## 6. Callers

Method: `lsp references` for each of the 352 public members (157 service, 191 provider, 4 part file), one query at a time; results in `tools/enc/erefs/`. A reference on a line that starts with `//` is counted as a doc-comment reference, not a caller. The declaration itself is excluded. Group = path of the referencing file: msg lib = `providers/messaging_provider.dart` + `providers/messaging/`; box svc = `services/box/`; ConnProv = `providers/connection_provider.dart` + `providers/connection/`; other providers = the rest of `providers/`; UI = `screens/` + `widgets/`; utils/main = the rest of `lib/` and `tool/`. Cross-check with `rg` on five provider members (`saveBoxUnsent` 1, `dropBoxUnsent` 5, `removeRawReplay` 4, `recordExists` 5, `decrypt` 5): equal to the LSP msg-lib counts.

| class | members | msg lib | box svc | ConnProv | contacts | dev link/list | other providers | UI | utils/main | provider file | service file | tests | doc refs |
|---|---|---|---|---|---|---|---|---|---|---|---|---|---|
| `EncryptionService` | 157 | 1 | 0 | 2 | 0 | 5 | 0 | 10 | 4 | 165 | 86 | 1772 | 148 |
| `EncryptionProvider` | 191 | 262 | 0 | 76 | 0 | 53 | 104 | 135 | 56 | 130 | 0 | 1922 | 103 |
| `EncryptionKeepKeys` | 4 | 0 | 0 | 1 | 0 | 0 | 0 | 5 | 0 | 0 | 0 | 36 | 4 |

`services/box/` and `services/contacts/` reference no member of either class; `services/box/box_catch_up.dart:11` imports only the typedef `WireKey`.

### Derived lists

**A. Provider public members whose only non-test references outside `encryption_provider.dart` (+ its part) are in the messaging library and/or `services/box/`**

| member | line | concern | msg lib refs | box svc refs |
|---|---|---|---|---|
| `addBoxTombstone` | 1986 | C7 | 1 | 0 |
| `adoptCarriedDeviceList` | 1544 | C4 | 1 | 0 |
| `adoptServedAccount` | 1387 | C4 | 4 | 0 |
| `allLocalMessageRecords` | 2086 | C6 | 2 | 0 |
| `announcedOwnList` | 1526 | C4 | 1 | 0 |
| `boxOwedDelivered` | 2001 | C7 | 1 | 0 |
| `boxSeenMarks` | 1994 | C7 | 2 | 0 |
| `boxTombstoneOf` | 1982 | C7 | 1 | 0 |
| `boxTombstoneSnapshot` | 1990 | C7 | 3 | 0 |
| `boxTombstoned` | 1978 | C7 | 1 | 0 |
| `boxUnsentWaiting` | 2060 | C7 | 4 | 0 |
| `boxUnsent` | 2050 | C7 | 1 | 0 |
| `buildSessionFromServedBundle` | 787 | C1 | 1 | 0 |
| `cacheDecryption` | 1815 | C6 | 5 | 0 |
| `cachedDeviceList` | 1170 | C4 | 28 | 0 |
| `calmHoldEligible` | 308 | C3 | 2 | 0 |
| `carriesOwnIdentity` | 532 | C3 | 1 | 0 |
| `clearBoxUnsent` | 2077 | C7 | 1 | 0 |
| `clearPendingPreKeyFetch` | 2294 | C2 | 1 | 0 |
| `confirmCalmKey` | 337 | C3 | 1 | 0 |
| `decrypt` | 508 | C1 | 5 | 0 |
| `drainReleasedFrames` | 296 | C3 | 1 | 0 |
| `dropBoxOwedDelivered` | 2009 | C7 | 3 | 0 |
| `dropBoxOwedOfPeer` | 2016 | C7 | 1 | 0 |
| `dropBoxUnsent` | 2056 | C7 | 5 | 0 |
| `dropParkedBoxActions` | 2039 | C7 | 1 | 0 |
| `encrypt` | 481 | C1 | 4 | 0 |
| `ensureSession` | 599 | C1 | 3 | 0 |
| `friendFrameIdentity` | 567 | C3 | 4 | 0 |
| `getDecryptedContent` | 1954 | C6 | 2 | 0 |
| `getVerifiedDeviceList` | 1206 | C4 | 9 | 0 |
| `hadIdentityReset` | 199 | C3 | 2 | 0 |
| `hasSessionWith` | 1790 | C1 | 3 | 0 |
| `holdCalm` | 312 | C3 | 1 | 0 |
| `holdForeignFrame` | 300 | C3 | 3 | 0 |
| `listIsByHandle` | 1353 | C4 | 1 | 0 |
| `localMessageRecords` | 2081 | C6 | 3 | 0 |
| `markBoxChatSeen` | 1997 | C7 | 1 | 0 |
| `markBoxListsReady` | 1509 | C4 | 1 | 0 |
| `markSessionRebuild` | 894 | C1 | 2 | 0 |
| `needsSessionRebuild` | 883 | C1 | 2 | 0 |
| `onBoxMediaDestroyed` | 187 | C6 | 1 | 0 |
| `oweBoxDelivered` | 2005 | C7 | 1 | 0 |
| `ownDeviceIdConfirmed` | 928 | C4 | 4 | 0 |
| `parkBoxAction` | 2020 | C7 | 1 | 0 |
| `parkedBoxActions` | 2033 | C7 | 1 | 0 |
| `peerListOwedByServer` | 1497 | C4 | 1 | 0 |
| `preKeyFromNewIdentity` | 554 | C1 | 1 | 0 |
| `preKeyWouldReplaceSession` | 539 | C1 | 2 | 0 |
| `purgeConversations` | 1866 | C6 | 1 | 0 |
| `purgeLocalPlaintext` | 2122 | C6 | 1 | 0 |
| `recordAnnouncedOwnList` | 1529 | C4 | 2 | 0 |
| `recordExists` | 1961 | C6 | 5 | 0 |
| `releaseCalm` | 319 | C3 | 1 | 0 |
| `removeRawReplay` | 2090 | C6 | 4 | 0 |
| `saveBoxUnsent` | 2043 | C7 | 1 | 0 |
| `saveDecryptedContent` | 1822 | C6 | 1 | 0 |
| `setBoxUnsentWaiting` | 2064 | C7 | 4 | 0 |
| `wireHeldByOther` | 1971 | C6 | 2 | 0 |
| `wireHolder` | 1975 | C6 | 4 | 0 |

Count: 60. By concern: C1 9, C2 1, C3 9, C4 10, C6 12, C7 19.

**B. Service public members whose only non-test caller is the provider file:** 128 of 157. By concern: C1 12, C2 4, C3 44, C4 10, C5 9, C6 26, C7 19, C8 1, C9 3.

**C. Service public members referenced from `lib/` outside both class files (the provider is bypassed):**

| member | line | concern | where |
|---|---|---|---|
| `adoptProvisionedIdentity` | 2579 | C5 | device_link_list 1 |
| `backupHoldsOwnIdentity` | 2830 | C5 | utils_main 1 |
| `boxTombstoneSnapshot` | 5237 | C7 | ui 2 |
| `boxUnsentWaits` | 5912 | C7 | messaging_lib 1 |
| `clearMaterialDeviceStamp` | 4181 | C4 | connection_provider 1 |
| `contentKv` | 268 | C10b | ui 3, utils_main 2 |
| `currentIdentityPublicKeyBase64` | 3950 | C3 | device_link_list 1 |
| `discardProvisionedIdentity` | 2773 | C5 | device_link_list 1 |
| `exportIdentityForBackup` | 2811 | C5 | utils_main 1 |
| `forgetWireClaims` | 5090 | C6 | ui 2 |
| `identityKeyPairForLinking` | 2799 | C5 | connection_provider 1, device_link_list 1 |
| `retentionWindow` | 4908 | C6 | ui 3 |
| `settleProvisionedIdentity` | 2761 | C5 | device_link_list 1 |

**D. Public members with NO non-test code reference anywhere in `lib/` (tests only, or none):** 23

| class | member | line | concern | kind | test refs |
|---|---|---|---|---|---|
| provider | `clearSessionRebuild` | 888 | C1 | method | 4 |
| provider | `flushDecryptedLedger` | 1848 | C6 | method | 1 |
| provider | `getPeerIdentityFingerprint` | 4302 | C3 | method | 0 |
| provider | `identityResetCompleted` | 3313 | C5 | property | 4 |
| provider | `identityResetShortened` | 3303 | C5 | property | 5 |
| provider | `isGeneratingMoreKeys` | 195 | C2 | property | 0 |
| provider | `isPeerVerified` | 410 | C3 | method | 1 |
| provider | `keepKeysBusy` | 234 | C5 | property | 0 |
| provider | `markE2EInitialized` | 4165 | C9 | method | 17 |
| provider | `peersCalmHeld` | 305 | C3 | property | 15 |
| provider | `pendingPreKeyFetches` | 466 | C2 | property | 6 |
| provider | `rawReplayExists` | 1967 | C6 | method | 0 |
| provider | `sessionRemoteIdentity` | 575 | C1 | method | 0 |
| provider | `stashOneTimePreKeysForTest` | 2803 | C2 | method | 2 |
| service | `debugIdentityStore` | 205 | C3 | property | 1 |
| service | `debugSavePeerIdentity` | 3925 | C3 | method | 8 |
| service | `debugSetContentKvOpener` | 287 | C10b | method | 2 |
| service | `debugSetContentKv` | 275 | C10b | method | 15 |
| service | `debugSetDualStorage` | 192 | C10a | method | 18 |
| service | `debugWrapSessionStore` | 355 | C1 | method | 1 |
| service | `deleteSession` | 3211 | C1 | method | 7 |
| service | `isInitialized` | 213 | C9 | property | 6 |
| service | `ownIdentitySince` | 1363 | C3 | property | 4 |

**E. Public members referenced in `lib/` only from inside their own class file (plus tests):** 18

| class | member | line | concern | kind | own-file refs | test refs |
|---|---|---|---|---|---|---|
| provider | `deviceMaterialMismatch` | 949 | C4 | property | 2 | 13 |
| provider | `identityIncomplete` | 217 | C3 | property | 1 | 14 |
| provider | `identityUploadLocked` | 3245 | C3 | property | 1 | 3 |
| provider | `invalidateDeviceList` | 1187 | C4 | method | 6 | 17 |
| provider | `kIdentityVerdictWait` | 1021 | C4 | field | 1 | 0 |
| provider | `loadDecryptedLedger` | 1844 | C6 | method | 1 | 0 |
| provider | `prepareFreshDeviceLife` | 1146 | C5 | method | 3 | 0 |
| provider | `restoreAfterPasscodeUnlock` | 4287 | C8 | method | 1 | 1 |
| provider | `restoreMayStartFresh` | 3263 | C5 | property | 1 | 1 |
| provider | `restoreUnfinished` | 3282 | C5 | property | 1 | 0 |
| provider | `revokeForPasscodeLock` | 4255 | C8 | method | 2 | 2 |
| service | `boxUnsentCap` | 5831 | C7 | field | 1 | 5 |
| service | `boxUnsentQueuedAtKey` | 5909 | C7 | field | 2 | 0 |
| service | `boxUnsentWaitingKey` | 5908 | C7 | field | 3 | 0 |
| service | `debugAfterAutoAcceptDecision` | 512 | C3 | field | 1 | 2 |
| service | `debugBeforeAutoAcceptSwap` | 507 | C3 | field | 1 | 3 |
| service | `getDecryptedContentMany` | 4629 | C6 | method | 1 | 1 |
| service | `placeholderContents` | 4308 | C6 | field | 3 | 1 |

Per-member table:

### Callers of public members of `EncryptionService` (157 members queried)

| member | line | concern | kind | msg lib | box svc | ConnProv | contacts | dev link/list | other providers | UI | utils/main | provider file | service file | tests | doc-comment refs |
|---|---|---|---|---|---|---|---|---|---|---|---|---|---|---|---|
| `accountAnchorSync` | 4037 | C3 | method | 0 | 0 | 0 | 0 | 0 | 0 | 0 | 0 | 1 | 0 | 8 | 1 |
| `acknowledgePeerIdentity` | 1042 | C3 | method | 0 | 0 | 0 | 0 | 0 | 0 | 0 | 0 | 1 | 2 | 11 | 7 |
| `activeUserId` | 220 | C9 | property | 0 | 0 | 0 | 0 | 0 | 0 | 0 | 0 | 7 | 0 | 6 | 0 |
| `addBoxTombstone` | 5251 | C7 | method | 0 | 0 | 0 | 0 | 0 | 0 | 0 | 0 | 1 | 0 | 12 | 1 |
| `adoptProvisionedIdentity` | 2579 | C5 | method | 0 | 0 | 0 | 0 | 1 | 0 | 0 | 0 | 0 | 0 | 12 | 6 |
| `adoptRestoredIdentity` | 2963 | C5 | method | 0 | 0 | 0 | 0 | 0 | 0 | 0 | 0 | 2 | 0 | 9 | 3 |
| `allLocalMessageRecords` | 5111 | C6 | method | 0 | 0 | 0 | 0 | 0 | 0 | 0 | 0 | 1 | 1 | 1 | 1 |
| `amnestyUnstampedPurgeObligations` | 6657 | C6 | method | 0 | 0 | 0 | 0 | 0 | 0 | 0 | 0 | 1 | 0 | 7 | 0 |
| `announcedOwnList` | 1924 | C4 | property | 0 | 0 | 0 | 0 | 0 | 0 | 0 | 0 | 1 | 0 | 0 | 0 |
| `backfillLedgerFromStore` | 6224 | C6 | method | 0 | 0 | 0 | 0 | 0 | 0 | 0 | 0 | 1 | 0 | 5 | 0 |
| `backupHoldsOwnIdentity` | 2830 | C5 | method | 0 | 0 | 0 | 0 | 0 | 0 | 0 | 1 | 0 | 0 | 0 | 0 |
| `backupIdentityPublicKey` | 2840 | C5 | method | 0 | 0 | 0 | 0 | 0 | 0 | 0 | 0 | 1 | 0 | 5 | 0 |
| `boxListsReadyAtMs` | 1921 | C4 | property | 0 | 0 | 0 | 0 | 0 | 0 | 0 | 0 | 1 | 0 | 4 | 0 |
| `boxOwedDelivered` | 5497 | C7 | method | 0 | 0 | 0 | 0 | 0 | 0 | 0 | 0 | 1 | 0 | 19 | 2 |
| `boxSeenMarks` | 5376 | C7 | method | 0 | 0 | 0 | 0 | 0 | 0 | 0 | 0 | 1 | 0 | 8 | 3 |
| `boxTombstoneOf` | 5213 | C7 | method | 0 | 0 | 0 | 0 | 0 | 0 | 0 | 0 | 1 | 1 | 5 | 3 |
| `boxTombstoneSnapshot` | 5237 | C7 | method | 0 | 0 | 0 | 0 | 0 | 0 | 2 | 0 | 1 | 0 | 2 | 1 |
| `boxTombstoned` | 5227 | C7 | method | 0 | 0 | 0 | 0 | 0 | 0 | 0 | 0 | 1 | 0 | 12 | 2 |
| `boxUnsentCap` | 5831 | C7 | field | 0 | 0 | 0 | 0 | 0 | 0 | 0 | 0 | 0 | 1 | 5 | 0 |
| `boxUnsentQueuedAtKey` | 5909 | C7 | field | 0 | 0 | 0 | 0 | 0 | 0 | 0 | 0 | 0 | 2 | 0 | 0 |
| `boxUnsentWaitingKey` | 5908 | C7 | field | 0 | 0 | 0 | 0 | 0 | 0 | 0 | 0 | 0 | 3 | 0 | 1 |
| `boxUnsentWaiting` | 5917 | C7 | method | 0 | 0 | 0 | 0 | 0 | 0 | 0 | 0 | 1 | 0 | 3 | 1 |
| `boxUnsentWaits` | 5912 | C7 | method | 1 | 0 | 0 | 0 | 0 | 0 | 0 | 0 | 0 | 3 | 0 | 0 |
| `boxUnsent` | 5880 | C7 | method | 0 | 0 | 0 | 0 | 0 | 0 | 0 | 0 | 1 | 0 | 11 | 1 |
| `buildSession` | 3235 | C1 | method | 0 | 0 | 0 | 0 | 0 | 0 | 0 | 0 | 4 | 0 | 118 | 1 |
| `bundleProvesIdentity` | 927 | C3 | method | 0 | 0 | 0 | 0 | 0 | 0 | 0 | 0 | 1 | 0 | 0 | 0 |
| `calmHoldEligible` | 896 | C3 | method | 0 | 0 | 0 | 0 | 0 | 0 | 0 | 0 | 1 | 0 | 6 | 1 |
| `carriesOwnIdentity` | 3963 | C3 | method | 0 | 0 | 0 | 0 | 0 | 0 | 0 | 0 | 1 | 0 | 0 | 1 |
| `clearAllKeys` | 6825 | C9 | method | 0 | 0 | 0 | 0 | 0 | 0 | 0 | 0 | 1 | 0 | 10 | 2 |
| `clearBoxUnsent` | 5992 | C7 | method | 0 | 0 | 0 | 0 | 0 | 0 | 0 | 0 | 1 | 0 | 2 | 1 |
| `clearDecryptedContentCache` | 4679 | C6 | method | 0 | 0 | 0 | 0 | 0 | 0 | 0 | 0 | 1 | 1 | 15 | 2 |
| `clearMaterialDeviceStamp` | 4181 | C4 | method | 0 | 0 | 1 | 0 | 0 | 0 | 0 | 0 | 0 | 0 | 2 | 0 |
| `clearSessionRebuild` | 1754 | C1 | method | 0 | 0 | 0 | 0 | 0 | 0 | 0 | 0 | 2 | 0 | 1 | 0 |
| `clearSessionRebuilds` | 1765 | C1 | method | 0 | 0 | 0 | 0 | 0 | 0 | 0 | 0 | 1 | 1 | 0 | 1 |
| `confirmMaterialDeviceId` | 4157 | C4 | method | 0 | 0 | 0 | 0 | 0 | 0 | 0 | 0 | 2 | 1 | 1 | 2 |
| `contentKv` | 268 | C10b | property | 0 | 0 | 0 | 0 | 0 | 0 | 3 | 2 | 0 | 0 | 37 | 0 |
| `currentIdentityPublicKeyBase64` | 3950 | C3 | method | 0 | 0 | 0 | 0 | 1 | 0 | 0 | 0 | 2 | 1 | 19 | 0 |
| `currentRegistrationId` | 4102 | C3 | method | 0 | 0 | 0 | 0 | 0 | 0 | 0 | 0 | 1 | 0 | 1 | 0 |
| `debugAfterAutoAcceptDecision` | 512 | C3 | field | 0 | 0 | 0 | 0 | 0 | 0 | 0 | 0 | 0 | 1 | 2 | 0 |
| `debugBeforeAutoAcceptSwap` | 507 | C3 | field | 0 | 0 | 0 | 0 | 0 | 0 | 0 | 0 | 0 | 1 | 3 | 0 |
| `debugIdentityStore` | 205 | C3 | property | 0 | 0 | 0 | 0 | 0 | 0 | 0 | 0 | 0 | 0 | 1 | 0 |
| `debugSavePeerIdentity` | 3925 | C3 | method | 0 | 0 | 0 | 0 | 0 | 0 | 0 | 0 | 0 | 0 | 8 | 0 |
| `debugSetContentKvOpener` | 287 | C10b | method | 0 | 0 | 0 | 0 | 0 | 0 | 0 | 0 | 0 | 0 | 2 | 0 |
| `debugSetContentKv` | 275 | C10b | method | 0 | 0 | 0 | 0 | 0 | 0 | 0 | 0 | 0 | 0 | 15 | 2 |
| `debugSetDualStorage` | 192 | C10a | method | 0 | 0 | 0 | 0 | 0 | 0 | 0 | 0 | 0 | 0 | 18 | 0 |
| `debugWrapSessionStore` | 355 | C1 | method | 0 | 0 | 0 | 0 | 0 | 0 | 0 | 0 | 0 | 0 | 1 | 1 |
| `decrypt` | 3528 | C1 | method | 0 | 0 | 0 | 0 | 0 | 0 | 0 | 0 | 1 | 0 | 77 | 2 |
| `decryptedLedgerIds` | 6268 | C6 | method | 0 | 0 | 0 | 0 | 0 | 0 | 0 | 0 | 1 | 0 | 15 | 0 |
| `deleteSession` | 3211 | C1 | method | 0 | 0 | 0 | 0 | 0 | 0 | 0 | 0 | 0 | 0 | 7 | 0 |
| `destroyableMessageIds` | 4952 | C6 | method | 0 | 0 | 0 | 0 | 0 | 0 | 0 | 0 | 1 | 0 | 4 | 3 |
| `deviceListPins` | 1812 | C4 | property | 0 | 0 | 0 | 0 | 0 | 0 | 0 | 0 | 1 | 0 | 9 | 0 |
| `discardProvisionedIdentity` | 2773 | C5 | method | 0 | 0 | 0 | 0 | 1 | 0 | 0 | 0 | 0 | 0 | 4 | 2 |
| `discardRestoredIdentity` | 2849 | C5 | method | 0 | 0 | 0 | 0 | 0 | 0 | 0 | 0 | 1 | 0 | 2 | 2 |
| `dismissOwnIdentityReplaced` | 1574 | C3 | method | 0 | 0 | 0 | 0 | 0 | 0 | 0 | 0 | 1 | 2 | 2 | 0 |
| `dismissPeerKeyChangeNote` | 1010 | C3 | method | 0 | 0 | 0 | 0 | 0 | 0 | 0 | 0 | 1 | 0 | 4 | 0 |
| `disposeMismatchedMaterialForReset` | 2290 | C5 | method | 0 | 0 | 0 | 0 | 0 | 0 | 0 | 0 | 1 | 0 | 2 | 0 |
| `dropBoxOwedDelivered` | 5535 | C7 | method | 0 | 0 | 0 | 0 | 0 | 0 | 0 | 0 | 1 | 0 | 3 | 1 |
| `dropBoxOwedOfPeer` | 5554 | C7 | method | 0 | 0 | 0 | 0 | 0 | 0 | 0 | 0 | 1 | 0 | 1 | 1 |
| `dropBoxUnsent` | 5977 | C7 | method | 0 | 0 | 0 | 0 | 0 | 0 | 0 | 0 | 1 | 0 | 2 | 1 |
| `dropParkedBoxActions` | 5715 | C7 | method | 0 | 0 | 0 | 0 | 0 | 0 | 0 | 0 | 1 | 0 | 0 | 1 |
| `encrypt` | 3454 | C1 | method | 0 | 0 | 0 | 0 | 0 | 0 | 0 | 0 | 1 | 0 | 68 | 2 |
| `enqueuePurge` | 6565 | C6 | method | 0 | 0 | 0 | 0 | 0 | 0 | 0 | 0 | 1 | 0 | 14 | 0 |
| `exportIdentityForBackup` | 2811 | C5 | method | 0 | 0 | 0 | 0 | 0 | 0 | 0 | 1 | 0 | 0 | 13 | 0 |
| `flushDecryptedLedger` | 6182 | C6 | method | 0 | 0 | 0 | 0 | 0 | 0 | 0 | 0 | 1 | 1 | 11 | 0 |
| `forgetDecryptedMany` | 6290 | C6 | method | 0 | 0 | 0 | 0 | 0 | 0 | 0 | 0 | 1 | 1 | 3 | 0 |
| `forgetKeyChangeLog` | 699 | C3 | method | 0 | 0 | 0 | 0 | 0 | 0 | 0 | 0 | 1 | 1 | 0 | 1 |
| `forgetWireClaims` | 5090 | C6 | method | 0 | 0 | 0 | 0 | 0 | 0 | 2 | 0 | 0 | 0 | 2 | 0 |
| `friendFrameIdentityOf` | 4091 | C3 | method | 0 | 0 | 0 | 0 | 0 | 0 | 0 | 0 | 1 | 0 | 0 | 1 |
| `generateMorePreKeys` | 3610 | C2 | method | 0 | 0 | 0 | 0 | 0 | 0 | 0 | 0 | 1 | 0 | 10 | 0 |
| `getDecryptedContentMany` | 4629 | C6 | method | 0 | 0 | 0 | 0 | 0 | 0 | 0 | 0 | 0 | 1 | 1 | 0 |
| `getDecryptedContent` | 4540 | C6 | method | 0 | 0 | 0 | 0 | 0 | 0 | 0 | 0 | 2 | 0 | 67 | 6 |
| `getIdentityFingerprint` | 3686 | C3 | method | 0 | 0 | 0 | 0 | 0 | 0 | 0 | 0 | 1 | 0 | 3 | 0 |
| `getKeyBundleForReupload` | 4196 | C2 | method | 0 | 0 | 0 | 0 | 0 | 0 | 0 | 0 | 2 | 0 | 11 | 0 |
| `getKeysForUpload` | 3135 | C2 | method | 0 | 0 | 0 | 0 | 0 | 0 | 0 | 0 | 3 | 0 | 37 | 0 |
| `getPeerIdentityFingerprint` | 3707 | C3 | method | 0 | 0 | 0 | 0 | 0 | 0 | 0 | 0 | 1 | 0 | 8 | 0 |
| `hasAnsweredSession` | 3198 | C1 | method | 0 | 0 | 0 | 0 | 0 | 0 | 0 | 0 | 1 | 0 | 5 | 1 |
| `hasSession` | 3187 | C1 | method | 0 | 0 | 0 | 0 | 0 | 0 | 0 | 0 | 2 | 0 | 8 | 0 |
| `holdCalm` | 909 | C3 | method | 0 | 0 | 0 | 0 | 0 | 0 | 0 | 0 | 1 | 0 | 2 | 1 |
| `holdForeignFrame` | 1173 | C3 | method | 0 | 0 | 0 | 0 | 0 | 0 | 0 | 0 | 1 | 0 | 3 | 1 |
| `holdsNoIdentity` | 4133 | C3 | method | 0 | 0 | 0 | 0 | 0 | 0 | 0 | 0 | 1 | 0 | 0 | 1 |
| `identityKeyPairForLinking` | 2799 | C5 | method | 0 | 0 | 1 | 0 | 1 | 0 | 0 | 0 | 0 | 0 | 7 | 0 |
| `identityMinted` | 365 | C3 | field | 0 | 0 | 0 | 0 | 0 | 0 | 0 | 0 | 2 | 1 | 5 | 1 |
| `initialize` | 2055 | C9 | method | 0 | 0 | 0 | 0 | 0 | 0 | 0 | 0 | 1 | 0 | 226 | 10 |
| `isInitialized` | 213 | C9 | property | 0 | 0 | 0 | 0 | 0 | 0 | 0 | 0 | 0 | 0 | 6 | 0 |
| `isPeerVerified` | 526 | C3 | method | 0 | 0 | 0 | 0 | 0 | 0 | 0 | 0 | 1 | 4 | 12 | 1 |
| `keyChangeLogOf` | 464 | C3 | method | 0 | 0 | 0 | 0 | 0 | 0 | 0 | 0 | 1 | 0 | 17 | 0 |
| `keyChangeWarnings` | 434 | C3 | field | 0 | 0 | 0 | 0 | 0 | 0 | 0 | 0 | 1 | 5 | 19 | 0 |
| `knownAddressesOf` | 487 | C3 | field | 0 | 0 | 0 | 0 | 0 | 0 | 0 | 0 | 1 | 1 | 3 | 0 |
| `localMessageRecords` | 5101 | C6 | method | 0 | 0 | 0 | 0 | 0 | 0 | 0 | 0 | 1 | 0 | 7 | 3 |
| `markBoxChatSeen` | 5401 | C7 | method | 0 | 0 | 0 | 0 | 0 | 0 | 0 | 0 | 1 | 0 | 6 | 1 |
| `markBoxListsReady` | 1943 | C4 | method | 0 | 0 | 0 | 0 | 0 | 0 | 0 | 0 | 1 | 0 | 3 | 0 |
| `markKeysPublished` | 2920 | C5 | method | 0 | 0 | 0 | 0 | 0 | 0 | 0 | 0 | 1 | 0 | 0 | 0 |
| `markOwnIdentityPublished` | 1554 | C3 | method | 0 | 0 | 0 | 0 | 0 | 0 | 0 | 0 | 1 | 0 | 3 | 1 |
| `markPeerVerified` | 543 | C3 | method | 0 | 0 | 0 | 0 | 0 | 0 | 0 | 0 | 1 | 0 | 2 | 1 |
| `markRestoreUnsettled` | 2881 | C5 | method | 0 | 0 | 0 | 0 | 0 | 0 | 0 | 0 | 1 | 0 | 4 | 0 |
| `markRetired` | 6089 | C6 | method | 0 | 0 | 0 | 0 | 0 | 0 | 0 | 0 | 1 | 2 | 2 | 1 |
| `materialDeviceStamp` | 4122 | C4 | method | 0 | 0 | 0 | 0 | 0 | 0 | 0 | 0 | 2 | 0 | 3 | 0 |
| `messageIdsForConversations` | 4927 | C6 | method | 0 | 0 | 0 | 0 | 0 | 0 | 0 | 0 | 1 | 0 | 4 | 2 |
| `needsKeyUpload` | 360 | C2 | field | 0 | 0 | 0 | 0 | 0 | 0 | 0 | 0 | 4 | 12 | 15 | 0 |
| `normalizeServerInstant` | 1378 | C3 | method | 0 | 0 | 0 | 0 | 0 | 0 | 0 | 0 | 1 | 1 | 0 | 1 |
| `onAccountAnchorPinned` | 502 | C3 | field | 0 | 0 | 0 | 0 | 0 | 0 | 0 | 0 | 1 | 1 | 1 | 1 |
| `onBeforeAnchorMoves` | 497 | C3 | field | 0 | 0 | 0 | 0 | 0 | 0 | 0 | 0 | 1 | 1 | 3 | 2 |
| `onOwnIdentityReplaced` | 1329 | C3 | field | 0 | 0 | 0 | 0 | 0 | 0 | 0 | 0 | 1 | 2 | 1 | 0 |
| `onPeerAutoAccepted` | 482 | C3 | field | 0 | 0 | 0 | 0 | 0 | 0 | 0 | 0 | 1 | 1 | 1 | 0 |
| `onPeerIdentityChanged` | 429 | C3 | field | 0 | 0 | 0 | 0 | 0 | 0 | 0 | 0 | 1 | 14 | 7 | 0 |
| `oweBoxDelivered` | 5516 | C7 | method | 0 | 0 | 0 | 0 | 0 | 0 | 0 | 0 | 1 | 0 | 14 | 1 |
| `ownIdentityReplacedAt` | 1326 | C3 | property | 0 | 0 | 0 | 0 | 0 | 0 | 0 | 0 | 1 | 0 | 27 | 0 |
| `ownIdentitySince` | 1363 | C3 | property | 0 | 0 | 0 | 0 | 0 | 0 | 0 | 0 | 0 | 0 | 4 | 2 |
| `parkBoxAction` | 5655 | C7 | method | 0 | 0 | 0 | 0 | 0 | 0 | 0 | 0 | 1 | 0 | 7 | 2 |
| `parkedBoxActions` | 5696 | C7 | method | 0 | 0 | 0 | 0 | 0 | 0 | 0 | 0 | 1 | 0 | 11 | 1 |
| `peerAccountAnchorForGate` | 3892 | C3 | method | 0 | 0 | 0 | 0 | 0 | 0 | 0 | 0 | 2 | 0 | 1 | 0 |
| `peerDeviceLists` | 1917 | C4 | property | 0 | 0 | 0 | 0 | 0 | 0 | 0 | 0 | 1 | 0 | 0 | 0 |
| `peerIdentityAt` | 3909 | C3 | method | 0 | 0 | 0 | 0 | 0 | 0 | 0 | 0 | 1 | 0 | 11 | 0 |
| `peerIdentityVerification` | 3729 | C3 | method | 0 | 0 | 0 | 0 | 0 | 0 | 0 | 0 | 2 | 0 | 17 | 0 |
| `peerKeyChangeNotes` | 442 | C3 | property | 0 | 0 | 0 | 0 | 0 | 0 | 0 | 0 | 1 | 0 | 22 | 0 |
| `peerTofuIdentityBase64` | 3803 | C3 | method | 0 | 0 | 0 | 0 | 0 | 0 | 0 | 0 | 4 | 5 | 80 | 2 |
| `peersCalmHeld` | 889 | C3 | property | 0 | 0 | 0 | 0 | 0 | 0 | 0 | 0 | 1 | 0 | 3 | 0 |
| `peersHeldForIdentity` | 421 | C3 | property | 0 | 0 | 0 | 0 | 0 | 0 | 0 | 0 | 1 | 0 | 6 | 0 |
| `peersRefusedIdentity` | 414 | C3 | property | 0 | 0 | 0 | 0 | 0 | 0 | 0 | 0 | 1 | 0 | 11 | 0 |
| `peersWithChangedIdentity` | 403 | C3 | property | 0 | 0 | 0 | 0 | 0 | 0 | 0 | 0 | 1 | 0 | 43 | 0 |
| `pendingSessionRebuilds` | 1714 | C1 | property | 0 | 0 | 0 | 0 | 0 | 0 | 0 | 0 | 1 | 0 | 13 | 0 |
| `placeholderContents` | 4308 | C6 | field | 0 | 0 | 0 | 0 | 0 | 0 | 0 | 0 | 0 | 3 | 1 | 0 |
| `preKeyFromNewIdentitySession` | 4001 | C1 | method | 0 | 0 | 0 | 0 | 0 | 0 | 0 | 0 | 1 | 0 | 0 | 1 |
| `preKeyWouldReplaceSession` | 3976 | C1 | method | 0 | 0 | 0 | 0 | 0 | 0 | 0 | 0 | 1 | 0 | 6 | 2 |
| `prunePendingSendRecords` | 6784 | C6 | method | 0 | 0 | 0 | 0 | 0 | 0 | 0 | 0 | 1 | 0 | 2 | 0 |
| `purgeBacklog` | 6626 | C6 | method | 0 | 0 | 0 | 0 | 0 | 0 | 0 | 0 | 1 | 0 | 13 | 0 |
| `rawReplayExists` | 6334 | C6 | method | 0 | 0 | 0 | 0 | 0 | 0 | 0 | 0 | 1 | 0 | 7 | 1 |
| `recordAnnouncedOwnList` | 1948 | C4 | method | 0 | 0 | 0 | 0 | 0 | 0 | 0 | 0 | 1 | 0 | 0 | 0 |
| `recordDeviceListPin` | 1825 | C4 | method | 0 | 0 | 0 | 0 | 0 | 0 | 0 | 0 | 1 | 0 | 3 | 0 |
| `recordExists` | 4568 | C6 | method | 0 | 0 | 0 | 0 | 0 | 0 | 0 | 0 | 1 | 0 | 7 | 3 |
| `recordOwnIdentityReplacedFromServer` | 1459 | C3 | method | 0 | 0 | 0 | 0 | 0 | 0 | 0 | 0 | 1 | 1 | 28 | 0 |
| `recordOwnIdentityReplaced` | 1417 | C3 | method | 0 | 0 | 0 | 0 | 0 | 0 | 0 | 0 | 1 | 2 | 5 | 0 |
| `recordPeerDeviceList` | 1929 | C4 | method | 0 | 0 | 0 | 0 | 0 | 0 | 0 | 0 | 3 | 0 | 4 | 0 |
| `recordPeerIdentityChangedFromServer` | 1207 | C3 | method | 0 | 0 | 0 | 0 | 0 | 0 | 0 | 0 | 1 | 0 | 37 | 1 |
| `recordSessionRebuilds` | 1738 | C1 | method | 0 | 0 | 0 | 0 | 0 | 0 | 0 | 0 | 1 | 1 | 1 | 1 |
| `releaseCalm` | 917 | C3 | method | 0 | 0 | 0 | 0 | 0 | 0 | 0 | 0 | 2 | 0 | 3 | 1 |
| `releaseRestoreHold` | 2913 | C5 | method | 0 | 0 | 0 | 0 | 0 | 0 | 0 | 0 | 3 | 3 | 0 | 1 |
| `removeDecryptedContent` | 4817 | C6 | method | 0 | 0 | 0 | 0 | 0 | 0 | 0 | 0 | 1 | 0 | 9 | 3 |
| `removePendingSendRecord` | 6515 | C6 | method | 0 | 0 | 0 | 0 | 0 | 0 | 0 | 0 | 1 | 0 | 1 | 0 |
| `removeRawReplay` | 6958 | C6 | method | 0 | 0 | 0 | 0 | 0 | 0 | 0 | 0 | 1 | 0 | 1 | 2 |
| `replaceStaleAccountAnchor` | 3842 | C3 | method | 0 | 0 | 0 | 0 | 0 | 0 | 0 | 0 | 1 | 0 | 3 | 1 |
| `resolvePurged` | 6714 | C6 | method | 0 | 0 | 0 | 0 | 0 | 0 | 0 | 0 | 2 | 0 | 5 | 1 |
| `retentionWindow` | 4908 | C6 | field | 0 | 0 | 0 | 0 | 0 | 0 | 3 | 0 | 0 | 1 | 4 | 1 |
| `retiredMessageIds` | 6075 | C6 | method | 0 | 0 | 0 | 0 | 0 | 0 | 0 | 0 | 1 | 0 | 6 | 0 |
| `revokeForPasscodeLock` | 6925 | C8 | method | 0 | 0 | 0 | 0 | 0 | 0 | 0 | 0 | 1 | 0 | 4 | 1 |
| `saveBoxUnsent` | 5841 | C7 | method | 0 | 0 | 0 | 0 | 0 | 0 | 0 | 0 | 1 | 0 | 16 | 1 |
| `saveDecryptedContent` | 4341 | C6 | method | 0 | 0 | 0 | 0 | 0 | 0 | 0 | 0 | 1 | 0 | 126 | 9 |
| `sessionRemoteIdentity` | 4045 | C1 | method | 0 | 0 | 0 | 0 | 0 | 0 | 0 | 0 | 1 | 0 | 4 | 1 |
| `setBoxUnsentWaiting` | 5941 | C7 | method | 0 | 0 | 0 | 0 | 0 | 0 | 0 | 0 | 1 | 0 | 3 | 1 |
| `settleProvisionedIdentity` | 2761 | C5 | method | 0 | 0 | 0 | 0 | 1 | 0 | 0 | 0 | 0 | 0 | 4 | 0 |
| `settleRestoredIdentity` | 2901 | C5 | method | 0 | 0 | 0 | 0 | 0 | 0 | 0 | 0 | 1 | 0 | 1 | 2 |
| `signRestoreProof` | 3117 | C5 | method | 0 | 0 | 0 | 0 | 0 | 0 | 0 | 0 | 2 | 0 | 1 | 0 |
| `stageAccountAnchor` | 3822 | C3 | method | 0 | 0 | 0 | 0 | 0 | 0 | 0 | 0 | 1 | 0 | 4 | 0 |
| `storedMessageIds` | 4998 | C6 | method | 0 | 0 | 0 | 0 | 0 | 0 | 0 | 0 | 1 | 0 | 2 | 1 |
| `tombstoneDestroyed` | 5266 | C7 | method | 0 | 0 | 0 | 0 | 0 | 0 | 0 | 0 | 1 | 0 | 5 | 0 |
| `wireHeldByOther` | 5035 | C6 | method | 0 | 0 | 0 | 0 | 0 | 0 | 0 | 0 | 1 | 0 | 5 | 3 |
| `wireHolder` | 5047 | C6 | method | 0 | 0 | 0 | 0 | 0 | 0 | 0 | 0 | 1 | 0 | 19 | 3 |
| **sum** | | | | 1 | 0 | 2 | 0 | 5 | 0 | 10 | 4 | 165 | 86 | 1772 | 148 |

### Callers of public members of `EncryptionProvider` (191 members queried)

| member | line | concern | kind | msg lib | box svc | ConnProv | contacts | dev link/list | other providers | UI | utils/main | provider file | service file | tests | doc-comment refs |
|---|---|---|---|---|---|---|---|---|---|---|---|---|---|---|---|
| `accountAnchorSync` | 580 | C3 | method | 4 | 0 | 1 | 0 | 0 | 0 | 0 | 0 | 0 | 0 | 2 | 0 |
| `accountLocked` | 3565 | C5 | property | 0 | 0 | 1 | 0 | 0 | 0 | 6 | 3 | 0 | 0 | 25 | 1 |
| `acknowledgePeerIdentity` | 4345 | C3 | method | 0 | 0 | 0 | 0 | 0 | 0 | 1 | 0 | 0 | 0 | 24 | 0 |
| `addBoxTombstone` | 1986 | C7 | method | 1 | 0 | 0 | 0 | 0 | 0 | 0 | 0 | 0 | 0 | 2 | 0 |
| `adoptCarriedDeviceList` | 1544 | C4 | method | 1 | 0 | 0 | 0 | 0 | 0 | 0 | 0 | 0 | 0 | 23 | 1 |
| `adoptServedAccount` | 1387 | C4 | method | 4 | 0 | 0 | 0 | 0 | 0 | 0 | 0 | 0 | 0 | 14 | 1 |
| `allLocalMessageRecords` | 2086 | C6 | method | 2 | 0 | 0 | 0 | 0 | 0 | 0 | 0 | 0 | 0 | 4 | 0 |
| `announcedOwnList` | 1526 | C4 | property | 1 | 0 | 0 | 0 | 0 | 0 | 0 | 0 | 0 | 0 | 3 | 0 |
| `awaitingIdentityVerdict` | 1014 | C4 | property | 0 | 0 | 0 | 0 | 0 | 0 | 1 | 2 | 0 | 0 | 3 | 0 |
| `boxOwedDelivered` | 2001 | C7 | method | 1 | 0 | 0 | 0 | 0 | 0 | 0 | 0 | 0 | 0 | 0 | 0 |
| `boxSeenMarks` | 1994 | C7 | method | 2 | 0 | 0 | 0 | 0 | 0 | 0 | 0 | 0 | 0 | 0 | 0 |
| `boxTombstoneOf` | 1982 | C7 | method | 1 | 0 | 0 | 0 | 0 | 0 | 0 | 0 | 0 | 0 | 0 | 0 |
| `boxTombstoneSnapshot` | 1990 | C7 | method | 3 | 0 | 0 | 0 | 0 | 0 | 0 | 0 | 0 | 0 | 0 | 0 |
| `boxTombstoned` | 1978 | C7 | method | 1 | 0 | 0 | 0 | 0 | 0 | 0 | 0 | 0 | 0 | 0 | 0 |
| `boxUnsentWaiting` | 2060 | C7 | method | 4 | 0 | 0 | 0 | 0 | 0 | 0 | 0 | 0 | 0 | 25 | 0 |
| `boxUnsent` | 2050 | C7 | method | 1 | 0 | 0 | 0 | 0 | 0 | 0 | 0 | 0 | 0 | 4 | 0 |
| `buildSessionFromServedBundle` | 787 | C1 | method | 1 | 0 | 0 | 0 | 0 | 0 | 0 | 0 | 0 | 0 | 0 | 0 |
| `cacheDecryption` | 1815 | C6 | method | 5 | 0 | 0 | 0 | 0 | 0 | 0 | 0 | 0 | 0 | 1 | 0 |
| `cachedDeviceList` | 1170 | C4 | method | 28 | 0 | 0 | 0 | 0 | 0 | 0 | 0 | 1 | 0 | 70 | 0 |
| `calmHoldEligible` | 308 | C3 | method | 2 | 0 | 0 | 0 | 0 | 0 | 0 | 0 | 0 | 0 | 1 | 1 |
| `cancelIdentityReset` | 3414 | C5 | method | 0 | 0 | 0 | 0 | 0 | 0 | 2 | 0 | 0 | 0 | 1 | 0 |
| `carriesOwnIdentity` | 532 | C3 | method | 1 | 0 | 0 | 0 | 0 | 0 | 0 | 0 | 0 | 0 | 1 | 1 |
| `checkPreviousDeviceLife` | 1029 | C4 | method | 0 | 0 | 0 | 0 | 0 | 0 | 0 | 1 | 0 | 0 | 8 | 0 |
| `clearAll` | 4171 | C9 | method | 0 | 0 | 2 | 0 | 0 | 0 | 0 | 0 | 0 | 0 | 20 | 2 |
| `clearBoxUnsent` | 2077 | C7 | method | 1 | 0 | 0 | 0 | 0 | 0 | 0 | 0 | 0 | 0 | 0 | 0 |
| `clearEncryptionKeys` | 4550 | C9 | method | 0 | 0 | 0 | 0 | 0 | 0 | 1 | 1 | 0 | 0 | 3 | 0 |
| `clearIdentityResetRequestStatus` | 3315 | C5 | method | 0 | 0 | 0 | 0 | 0 | 0 | 1 | 0 | 0 | 0 | 0 | 1 |
| `clearLocalDecryptedContentCache` | 2100 | C6 | method | 0 | 0 | 0 | 0 | 0 | 0 | 1 | 0 | 0 | 0 | 1 | 0 |
| `clearPendingPreKeyFetch` | 2294 | C2 | method | 1 | 0 | 0 | 0 | 0 | 0 | 0 | 0 | 0 | 0 | 0 | 0 |
| `clearRecoveryKeySetResult` | 3652 | C5 | method | 0 | 0 | 0 | 0 | 0 | 0 | 0 | 3 | 0 | 0 | 0 | 0 |
| `clearSessionRebuild` | 888 | C1 | method | 0 | 0 | 0 | 0 | 0 | 0 | 0 | 0 | 0 | 0 | 4 | 0 |
| `confirmCalmKey` | 337 | C3 | method | 1 | 0 | 0 | 0 | 0 | 0 | 0 | 0 | 0 | 0 | 2 | 1 |
| `decrypt` | 508 | C1 | method | 5 | 0 | 0 | 0 | 0 | 0 | 0 | 0 | 0 | 0 | 3 | 5 |
| `deviceMaterialMismatch` | 949 | C4 | property | 0 | 0 | 0 | 0 | 0 | 0 | 0 | 0 | 2 | 0 | 13 | 1 |
| `diagStorageSets` | 1855 | C6 | method | 0 | 0 | 0 | 0 | 0 | 0 | 1 | 0 | 0 | 0 | 2 | 0 |
| `dismissOwnIdentityReplaced` | 4540 | C3 | method | 0 | 0 | 0 | 0 | 0 | 0 | 1 | 0 | 0 | 0 | 1 | 0 |
| `dismissPeerKeyChangeNote` | 445 | C3 | method | 0 | 0 | 0 | 0 | 0 | 0 | 1 | 0 | 0 | 0 | 0 | 0 |
| `dispose` | 4595 | C9 | method | 2 | 0 | 1 | 0 | 1 | 3 | 49 | 6 | 1 | 0 | 153 | 4 |
| `drainPurgeBacklog` | 2162 | C6 | method | 0 | 0 | 1 | 0 | 0 | 0 | 0 | 0 | 0 | 0 | 4 | 0 |
| `drainReleasedFrames` | 296 | C3 | method | 1 | 0 | 0 | 0 | 0 | 0 | 0 | 0 | 0 | 0 | 1 | 2 |
| `dropBoxOwedDelivered` | 2009 | C7 | method | 3 | 0 | 0 | 0 | 0 | 0 | 0 | 0 | 0 | 0 | 0 | 0 |
| `dropBoxOwedOfPeer` | 2016 | C7 | method | 1 | 0 | 0 | 0 | 0 | 0 | 0 | 0 | 0 | 0 | 0 | 0 |
| `dropBoxUnsent` | 2056 | C7 | method | 5 | 0 | 0 | 0 | 0 | 0 | 0 | 0 | 0 | 0 | 0 | 0 |
| `dropParkedBoxActions` | 2039 | C7 | method | 1 | 0 | 0 | 0 | 0 | 0 | 0 | 0 | 0 | 0 | 0 | 0 |
| `encrypt` | 481 | C1 | method | 4 | 0 | 0 | 0 | 0 | 0 | 0 | 0 | 0 | 0 | 4 | 1 |
| `encryptionService` | 135 | C5 | property | 0 | 0 | 2 | 0 | 0 | 0 | 7 | 4 | 0 | 0 | 141 | 0 |
| `ensureSession` | 599 | C1 | method | 3 | 0 | 0 | 0 | 0 | 0 | 0 | 0 | 0 | 0 | 41 | 9 |
| `flushDecryptedLedger` | 1848 | C6 | method | 0 | 0 | 0 | 0 | 0 | 0 | 0 | 0 | 0 | 0 | 1 | 0 |
| `forgetKeyChangeLog` | 433 | C3 | method | 1 | 0 | 1 | 0 | 0 | 0 | 0 | 0 | 0 | 0 | 0 | 0 |
| `forgetPreviousDeviceLife` | 1125 | C4 | method | 0 | 0 | 1 | 0 | 0 | 0 | 0 | 0 | 0 | 0 | 0 | 1 |
| `friendAnsweredSession` | 1798 | C1 | method | 0 | 0 | 1 | 0 | 0 | 0 | 0 | 0 | 0 | 0 | 0 | 0 |
| `friendFrameIdentity` | 567 | C3 | method | 4 | 0 | 0 | 0 | 0 | 0 | 0 | 0 | 0 | 0 | 0 | 0 |
| `getCachedDecryption` | 1810 | C6 | method | 0 | 0 | 0 | 0 | 0 | 0 | 0 | 2 | 0 | 0 | 1 | 0 |
| `getDecryptedContent` | 1954 | C6 | method | 2 | 0 | 0 | 0 | 0 | 0 | 0 | 0 | 0 | 0 | 8 | 1 |
| `getIdentityFingerprint` | 4298 | C3 | method | 0 | 0 | 0 | 0 | 0 | 0 | 2 | 0 | 0 | 0 | 1 | 0 |
| `getPeerIdentityFingerprint` | 4302 | C3 | method | 0 | 0 | 0 | 0 | 0 | 0 | 0 | 0 | 0 | 0 | 0 | 0 |
| `getVerifiedDeviceList` | 1206 | C4 | method | 9 | 0 | 0 | 0 | 0 | 0 | 0 | 0 | 2 | 0 | 54 | 2 |
| `hadIdentityReset` | 199 | C3 | property | 2 | 0 | 0 | 0 | 0 | 0 | 0 | 0 | 0 | 0 | 0 | 0 |
| `hasIdentityBackup` | 3549 | C5 | property | 0 | 0 | 0 | 0 | 0 | 0 | 2 | 0 | 0 | 0 | 8 | 0 |
| `hasRecoveryPhrase` | 3556 | C5 | property | 0 | 0 | 0 | 0 | 0 | 0 | 6 | 0 | 0 | 0 | 5 | 1 |
| `hasSessionWith` | 1790 | C1 | method | 3 | 0 | 0 | 0 | 0 | 0 | 0 | 0 | 0 | 0 | 9 | 0 |
| `holdCalm` | 312 | C3 | method | 1 | 0 | 0 | 0 | 0 | 0 | 0 | 0 | 0 | 0 | 0 | 0 |
| `holdForeignFrame` | 300 | C3 | method | 3 | 0 | 0 | 0 | 0 | 0 | 0 | 0 | 0 | 0 | 1 | 1 |
| `identityCheckUnavailable` | 250 | C3 | property | 0 | 0 | 0 | 0 | 0 | 0 | 4 | 3 | 1 | 0 | 5 | 0 |
| `identityIncomplete` | 217 | C3 | property | 0 | 0 | 0 | 0 | 0 | 0 | 0 | 0 | 1 | 0 | 14 | 0 |
| `identityResetCompleted` | 3313 | C5 | property | 0 | 0 | 0 | 0 | 0 | 0 | 0 | 0 | 0 | 0 | 4 | 0 |
| `identityResetDeadline` | 3300 | C5 | property | 0 | 0 | 0 | 0 | 0 | 0 | 3 | 0 | 0 | 0 | 16 | 0 |
| `identityResetNoAnswerStatus` | 3363 | C5 | field | 0 | 0 | 0 | 0 | 0 | 0 | 1 | 0 | 1 | 0 | 0 | 2 |
| `identityResetPhraseTooNewStatus` | 3372 | C5 | field | 0 | 0 | 0 | 0 | 0 | 0 | 4 | 0 | 1 | 0 | 6 | 1 |
| `identityResetRequestStatus` | 3309 | C5 | property | 0 | 0 | 0 | 0 | 0 | 0 | 2 | 0 | 0 | 0 | 5 | 0 |
| `identityResetShortened` | 3303 | C5 | property | 0 | 0 | 0 | 0 | 0 | 0 | 0 | 0 | 0 | 0 | 5 | 0 |
| `identityUploadLocked` | 3245 | C3 | property | 0 | 0 | 0 | 0 | 0 | 0 | 0 | 0 | 1 | 0 | 3 | 0 |
| `initializeE2E` | 2388 | C9 | method | 0 | 0 | 1 | 0 | 0 | 0 | 0 | 0 | 3 | 0 | 84 | 0 |
| `invalidateDeviceList` | 1187 | C4 | method | 0 | 0 | 0 | 0 | 0 | 0 | 0 | 0 | 6 | 0 | 17 | 3 |
| `isBoxOnlyPeer` | 1341 | C4 | field | 0 | 0 | 1 | 0 | 0 | 0 | 0 | 0 | 5 | 0 | 8 | 5 |
| `isE2EReady` | 192 | C9 | property | 20 | 0 | 2 | 0 | 0 | 0 | 5 | 1 | 0 | 0 | 53 | 2 |
| `isGeneratingMoreKeys` | 195 | C2 | property | 0 | 0 | 0 | 0 | 0 | 0 | 0 | 0 | 0 | 0 | 0 | 0 |
| `isPeerVerified` | 410 | C3 | method | 0 | 0 | 0 | 0 | 0 | 0 | 0 | 0 | 0 | 0 | 1 | 0 |
| `kIdentityVerdictWait` | 1021 | C4 | field | 0 | 0 | 0 | 0 | 0 | 0 | 0 | 0 | 1 | 0 | 0 | 1 |
| `keepKeysBusy` | 234 | C5 | property | 0 | 0 | 0 | 0 | 0 | 0 | 0 | 0 | 0 | 0 | 0 | 0 |
| `keepKeysPending` | 227 | C5 | property | 0 | 0 | 1 | 0 | 0 | 0 | 2 | 3 | 0 | 0 | 25 | 1 |
| `keepsDeviceListFor` | 1334 | C4 | field | 0 | 0 | 1 | 0 | 0 | 0 | 0 | 0 | 1 | 0 | 9 | 0 |
| `keyChangeWarnings` | 456 | C3 | property | 0 | 0 | 0 | 0 | 0 | 0 | 1 | 0 | 0 | 0 | 12 | 1 |
| `linkDisposesStaleMaterial` | 3254 | C5 | property | 0 | 0 | 0 | 0 | 0 | 0 | 2 | 1 | 2 | 0 | 9 | 4 |
| `linkGateway` | 1164 | C5 | method | 0 | 0 | 0 | 0 | 0 | 0 | 1 | 1 | 0 | 0 | 10 | 0 |
| `listIsByHandle` | 1353 | C4 | method | 1 | 0 | 0 | 0 | 0 | 0 | 0 | 0 | 4 | 0 | 3 | 3 |
| `listsByHandle` | 1349 | C4 | field | 0 | 0 | 1 | 0 | 0 | 0 | 0 | 0 | 1 | 0 | 18 | 1 |
| `loadDecryptedLedger` | 1844 | C6 | method | 0 | 0 | 0 | 0 | 0 | 0 | 0 | 0 | 1 | 0 | 0 | 0 |
| `loadPeerIdentityVerification` | 4319 | C3 | method | 0 | 0 | 0 | 0 | 0 | 0 | 1 | 0 | 0 | 0 | 11 | 0 |
| `localMessageRecords` | 2081 | C6 | method | 3 | 0 | 0 | 0 | 0 | 0 | 0 | 0 | 0 | 0 | 6 | 1 |
| `lookupBoxPeerList` | 1365 | C4 | field | 0 | 0 | 1 | 0 | 0 | 0 | 0 | 0 | 1 | 0 | 18 | 2 |
| `markAccountLocked` | 3570 | C5 | method | 0 | 0 | 0 | 0 | 0 | 0 | 0 | 2 | 0 | 0 | 1 | 0 |
| `markBoxChatSeen` | 1997 | C7 | method | 1 | 0 | 0 | 0 | 0 | 0 | 0 | 0 | 0 | 0 | 0 | 0 |
| `markBoxListsReady` | 1509 | C4 | method | 1 | 0 | 0 | 0 | 0 | 0 | 0 | 0 | 0 | 0 | 3 | 0 |
| `markE2EInitialized` | 4165 | C9 | method | 0 | 0 | 0 | 0 | 0 | 0 | 0 | 0 | 0 | 0 | 17 | 0 |
| `markPeerVerified` | 414 | C3 | method | 0 | 0 | 0 | 0 | 0 | 0 | 1 | 0 | 0 | 0 | 0 | 0 |
| `markSessionRebuild` | 894 | C1 | method | 2 | 0 | 0 | 0 | 0 | 0 | 0 | 0 | 2 | 0 | 14 | 0 |
| `needsDeviceLink` | 3288 | C5 | property | 0 | 0 | 1 | 0 | 0 | 0 | 4 | 3 | 1 | 0 | 26 | 2 |
| `needsSessionRebuild` | 883 | C1 | method | 2 | 0 | 0 | 0 | 0 | 0 | 0 | 0 | 0 | 0 | 15 | 0 |
| `notifyListeners` | 1060 | C9 | method | 63 | 0 | 8 | 0 | 52 | 101 | 4 | 3 | 48 | 0 | 46 | 4 |
| `onAnchorMoved` | 292 | C3 | field | 0 | 0 | 1 | 0 | 0 | 0 | 0 | 0 | 2 | 0 | 1 | 0 |
| `onBoxMediaDestroyed` | 187 | C6 | field | 1 | 0 | 0 | 0 | 0 | 0 | 0 | 0 | 1 | 0 | 0 | 0 |
| `onConnect` | 4107 | C9 | method | 0 | 0 | 1 | 0 | 0 | 0 | 0 | 0 | 0 | 0 | 8 | 0 |
| `onDeviceListChanged` | 1782 | C4 | method | 0 | 0 | 1 | 0 | 0 | 0 | 0 | 0 | 0 | 0 | 0 | 0 |
| `onDeviceListInvalidated` | 180 | C4 | field | 0 | 0 | 1 | 0 | 0 | 0 | 0 | 0 | 1 | 0 | 4 | 2 |
| `onDeviceListUpdated` | 3197 | C5 | method | 0 | 0 | 1 | 0 | 0 | 0 | 0 | 0 | 0 | 0 | 4 | 0 |
| `onDeviceList` | 1767 | C4 | method | 0 | 0 | 1 | 0 | 0 | 0 | 0 | 0 | 0 | 0 | 9 | 0 |
| `onDisconnect` | 4154 | C9 | method | 0 | 0 | 2 | 0 | 0 | 0 | 0 | 0 | 0 | 0 | 3 | 0 |
| `onE2EReady` | 173 | C9 | field | 0 | 0 | 1 | 0 | 0 | 0 | 0 | 0 | 1 | 0 | 35 | 0 |
| `onFreshDeviceLife` | 1137 | C5 | field | 0 | 0 | 1 | 0 | 0 | 0 | 0 | 0 | 1 | 0 | 3 | 1 |
| `onHeldFramesReleased` | 287 | C3 | field | 0 | 0 | 1 | 0 | 0 | 0 | 0 | 0 | 2 | 0 | 5 | 0 |
| `onIdentityBackup` | 3057 | C5 | method | 0 | 0 | 1 | 0 | 0 | 0 | 0 | 0 | 0 | 0 | 22 | 0 |
| `onIdentityResetCancelResult` | 3533 | C5 | method | 0 | 0 | 1 | 0 | 0 | 0 | 0 | 0 | 0 | 0 | 0 | 0 |
| `onIdentityResetCancelled` | 3523 | C5 | method | 0 | 0 | 1 | 0 | 0 | 0 | 0 | 0 | 0 | 0 | 1 | 0 |
| `onIdentityResetPending` | 3512 | C5 | method | 0 | 0 | 1 | 0 | 0 | 0 | 0 | 0 | 0 | 0 | 10 | 0 |
| `onIdentityResetStatus` | 3487 | C5 | method | 0 | 0 | 1 | 0 | 0 | 0 | 0 | 0 | 0 | 0 | 5 | 0 |
| `onKeyBundleUploaded` | 2678 | C2 | method | 0 | 0 | 3 | 0 | 0 | 0 | 0 | 0 | 0 | 0 | 78 | 0 |
| `onOneTimePreKeysUploaded` | 3701 | C2 | method | 0 | 0 | 1 | 0 | 0 | 0 | 0 | 0 | 0 | 0 | 0 | 0 |
| `onOwnIdentityReplaced` | 3673 | C3 | method | 0 | 0 | 1 | 0 | 0 | 0 | 0 | 0 | 0 | 0 | 4 | 0 |
| `onOwnKeyBundleStatus` | 3770 | C3 | method | 0 | 0 | 1 | 0 | 0 | 0 | 0 | 0 | 0 | 0 | 106 | 0 |
| `onPasscodeLockRestore` | 4276 | C8 | field | 0 | 0 | 1 | 0 | 0 | 0 | 0 | 0 | 1 | 0 | 3 | 0 |
| `onPasscodeLockRevoke` | 4275 | C8 | field | 0 | 0 | 1 | 0 | 0 | 0 | 0 | 0 | 1 | 0 | 1 | 1 |
| `onPreKeyBundleResponse` | 3709 | C2 | method | 0 | 0 | 1 | 0 | 0 | 0 | 0 | 0 | 0 | 0 | 23 | 0 |
| `onPreKeysLow` | 4009 | C2 | method | 0 | 0 | 1 | 0 | 0 | 0 | 0 | 0 | 0 | 0 | 6 | 0 |
| `onPreviousDeviceLife` | 1091 | C4 | field | 0 | 0 | 1 | 0 | 0 | 0 | 0 | 0 | 1 | 0 | 0 | 0 |
| `onRecoveryKeySet` | 3633 | C5 | method | 0 | 0 | 1 | 0 | 0 | 0 | 0 | 0 | 0 | 0 | 31 | 1 |
| `onRecoveryPhraseEnrolled` | 3484 | C5 | field | 0 | 0 | 1 | 0 | 0 | 0 | 0 | 0 | 2 | 0 | 2 | 1 |
| `onRegistrationLockNonce` | 3082 | C5 | method | 0 | 0 | 1 | 0 | 0 | 0 | 0 | 0 | 0 | 0 | 11 | 0 |
| `onSessionRebuildNeeded` | 4079 | C1 | method | 0 | 0 | 1 | 0 | 0 | 0 | 0 | 0 | 0 | 0 | 6 | 0 |
| `oweBoxDelivered` | 2005 | C7 | method | 1 | 0 | 0 | 0 | 0 | 0 | 0 | 0 | 0 | 0 | 0 | 0 |
| `owedEnrolment` | 241 | C5 | property | 0 | 0 | 0 | 0 | 0 | 0 | 0 | 1 | 0 | 0 | 14 | 1 |
| `ownDeviceIdConfirmed` | 928 | C4 | property | 4 | 0 | 0 | 0 | 0 | 0 | 0 | 0 | 0 | 0 | 0 | 0 |
| `ownDeviceId` | 915 | C4 | property | 14 | 0 | 0 | 0 | 0 | 0 | 2 | 0 | 0 | 0 | 0 | 3 |
| `ownIdentityConfirmedPublished` | 3623 | C3 | property | 0 | 0 | 0 | 0 | 0 | 0 | 0 | 3 | 0 | 0 | 6 | 1 |
| `ownIdentityPublished` | 3608 | C3 | property | 0 | 0 | 0 | 0 | 0 | 0 | 0 | 1 | 0 | 0 | 0 | 1 |
| `ownIdentityReplacedAt` | 463 | C3 | property | 0 | 0 | 0 | 0 | 0 | 0 | 1 | 0 | 0 | 0 | 0 | 0 |
| `parkBoxAction` | 2020 | C7 | method | 1 | 0 | 0 | 0 | 0 | 0 | 0 | 0 | 0 | 0 | 0 | 0 |
| `parkedBoxActions` | 2033 | C7 | method | 1 | 0 | 0 | 0 | 0 | 0 | 0 | 0 | 0 | 0 | 0 | 0 |
| `peerKeyChangeLog` | 428 | C3 | method | 0 | 0 | 0 | 0 | 0 | 0 | 1 | 0 | 0 | 0 | 21 | 0 |
| `peerKeyChangeNotes` | 439 | C3 | property | 0 | 0 | 0 | 0 | 0 | 0 | 1 | 0 | 0 | 0 | 0 | 0 |
| `peerListOwedByServer` | 1497 | C4 | method | 1 | 0 | 0 | 0 | 0 | 0 | 0 | 0 | 1 | 0 | 9 | 0 |
| `peersCalmHeld` | 305 | C3 | property | 0 | 0 | 0 | 0 | 0 | 0 | 0 | 0 | 0 | 0 | 15 | 0 |
| `peersRefusedIdentity` | 278 | C3 | property | 0 | 0 | 0 | 0 | 0 | 0 | 1 | 0 | 0 | 0 | 1 | 0 |
| `peersWithChangedIdentity` | 270 | C3 | property | 0 | 0 | 0 | 0 | 0 | 0 | 2 | 0 | 1 | 0 | 51 | 0 |
| `peersWithHeldMessages` | 282 | C3 | property | 1 | 0 | 0 | 0 | 0 | 0 | 1 | 0 | 1 | 0 | 14 | 0 |
| `pendingPreKeyFetches` | 466 | C2 | property | 0 | 0 | 0 | 0 | 0 | 0 | 0 | 0 | 0 | 0 | 6 | 0 |
| `preKeyFromNewIdentity` | 554 | C1 | method | 1 | 0 | 0 | 0 | 0 | 0 | 0 | 0 | 0 | 0 | 0 | 0 |
| `preKeyWouldReplaceSession` | 539 | C1 | method | 2 | 0 | 0 | 0 | 0 | 0 | 0 | 0 | 0 | 0 | 0 | 1 |
| `prepareFreshDeviceLife` | 1146 | C5 | method | 0 | 0 | 0 | 0 | 0 | 0 | 0 | 0 | 3 | 0 | 0 | 1 |
| `previousDeviceLife` | 996 | C4 | property | 0 | 0 | 1 | 0 | 0 | 0 | 0 | 0 | 3 | 0 | 3 | 5 |
| `previousLifeCheckedFor` | 1000 | C4 | property | 0 | 0 | 0 | 0 | 0 | 0 | 0 | 2 | 0 | 0 | 0 | 0 |
| `purgeConversations` | 1866 | C6 | method | 1 | 0 | 0 | 0 | 0 | 0 | 0 | 0 | 0 | 0 | 1 | 0 |
| `purgeLocalPlaintext` | 2122 | C6 | method | 1 | 0 | 0 | 0 | 0 | 0 | 0 | 0 | 2 | 0 | 1 | 1 |
| `rawReplayExists` | 1967 | C6 | method | 0 | 0 | 0 | 0 | 0 | 0 | 0 | 0 | 0 | 0 | 0 | 0 |
| `recordAnnouncedOwnList` | 1529 | C4 | method | 2 | 0 | 0 | 0 | 0 | 0 | 0 | 0 | 0 | 0 | 0 | 0 |
| `recordExists` | 1961 | C6 | method | 5 | 0 | 0 | 0 | 0 | 0 | 0 | 0 | 0 | 0 | 4 | 0 |
| `recoveryKeyLegacy` | 3630 | C5 | property | 0 | 0 | 0 | 0 | 0 | 0 | 3 | 0 | 0 | 0 | 9 | 0 |
| `recoveryKeySetResult` | 3543 | C5 | property | 0 | 0 | 0 | 0 | 0 | 0 | 0 | 3 | 0 | 0 | 2 | 0 |
| `recoveryKeyStoredByServerCopy` | 3462 | C5 | method | 0 | 0 | 0 | 0 | 0 | 0 | 0 | 1 | 0 | 0 | 0 | 0 |
| `refreshOwnAccountStatus` | 3408 | C5 | method | 0 | 0 | 1 | 0 | 0 | 0 | 0 | 1 | 3 | 0 | 4 | 1 |
| `releaseCalm` | 319 | C3 | method | 1 | 0 | 0 | 0 | 0 | 0 | 0 | 0 | 0 | 0 | 0 | 0 |
| `removeRawReplay` | 2090 | C6 | method | 4 | 0 | 0 | 0 | 0 | 0 | 0 | 0 | 0 | 0 | 0 | 0 |
| `requestAccountLockStatus` | 3583 | C5 | method | 0 | 0 | 1 | 0 | 0 | 0 | 0 | 2 | 0 | 0 | 2 | 0 |
| `requestIdentityBackup` | 3039 | C5 | method | 0 | 0 | 0 | 0 | 0 | 0 | 0 | 2 | 2 | 0 | 0 | 0 |
| `requestIdentityReset` | 3380 | C5 | method | 0 | 0 | 0 | 0 | 0 | 0 | 2 | 0 | 0 | 0 | 2 | 0 |
| `restoreAfterPasscodeUnlock` | 4287 | C8 | method | 0 | 0 | 0 | 0 | 0 | 0 | 0 | 0 | 1 | 0 | 1 | 1 |
| `restoreFailure` | 2825 | C5 | property | 0 | 0 | 0 | 0 | 0 | 0 | 1 | 0 | 0 | 0 | 12 | 0 |
| `restoreFromPhrase` | 2869 | C5 | method | 0 | 0 | 0 | 0 | 0 | 0 | 1 | 0 | 0 | 0 | 13 | 1 |
| `restoreMayStartFresh` | 3263 | C5 | property | 0 | 0 | 0 | 0 | 0 | 0 | 0 | 0 | 1 | 0 | 1 | 0 |
| `restoreStage` | 2822 | C5 | property | 0 | 0 | 0 | 0 | 0 | 0 | 1 | 0 | 0 | 0 | 14 | 2 |
| `restoreUnfinished` | 3282 | C5 | property | 0 | 0 | 0 | 0 | 0 | 0 | 0 | 0 | 1 | 0 | 0 | 0 |
| `retryE2EInit` | 261 | C9 | method | 0 | 0 | 1 | 0 | 0 | 0 | 1 | 0 | 4 | 0 | 1 | 0 |
| `revokeForPasscodeLock` | 4255 | C8 | method | 0 | 0 | 0 | 0 | 0 | 0 | 0 | 0 | 2 | 0 | 2 | 1 |
| `saveBoxUnsent` | 2043 | C7 | method | 1 | 0 | 0 | 0 | 0 | 0 | 0 | 0 | 0 | 0 | 3 | 0 |
| `saveDecryptedContent` | 1822 | C6 | method | 1 | 0 | 0 | 0 | 0 | 0 | 0 | 0 | 0 | 0 | 9 | 0 |
| `servedBundleFor` | 1359 | C4 | field | 0 | 0 | 1 | 0 | 0 | 0 | 0 | 0 | 2 | 0 | 7 | 0 |
| `sessionRebuildPeers` | 2830 | C1 | field | 0 | 0 | 1 | 0 | 0 | 0 | 0 | 0 | 1 | 0 | 5 | 1 |
| `sessionRemoteIdentity` | 575 | C1 | method | 0 | 0 | 0 | 0 | 0 | 0 | 0 | 0 | 0 | 0 | 0 | 0 |
| `setBoxUnsentWaiting` | 2064 | C7 | method | 4 | 0 | 0 | 0 | 0 | 0 | 0 | 0 | 0 | 0 | 0 | 0 |
| `setEmitCallback` | 473 | C10a | method | 0 | 0 | 1 | 0 | 0 | 0 | 0 | 0 | 0 | 0 | 77 | 1 |
| `setOwnDeviceId` | 934 | C4 | method | 0 | 0 | 1 | 0 | 0 | 0 | 0 | 0 | 0 | 0 | 26 | 0 |
| `setRecoveryKey` | 3423 | C5 | method | 0 | 0 | 0 | 0 | 0 | 0 | 0 | 1 | 0 | 0 | 14 | 1 |
| `stampedDeviceRevoked` | 1106 | C4 | method | 0 | 0 | 1 | 0 | 0 | 0 | 0 | 0 | 1 | 0 | 3 | 1 |
| `stashOneTimePreKeysForTest` | 2803 | C2 | method | 0 | 0 | 0 | 0 | 0 | 0 | 0 | 0 | 0 | 0 | 2 | 0 |
| `stillPreviousDeviceLife` | 1095 | C4 | method | 0 | 0 | 2 | 0 | 0 | 0 | 0 | 0 | 0 | 0 | 0 | 0 |
| `storedSessionDeviceId` | 968 | C4 | field | 0 | 0 | 1 | 0 | 0 | 0 | 0 | 0 | 1 | 0 | 12 | 0 |
| `sweepDestroyablePlaintext` | 1909 | C6 | method | 0 | 0 | 2 | 0 | 0 | 0 | 0 | 0 | 0 | 0 | 14 | 2 |
| `takeIdentityMinted` | 204 | C3 | method | 0 | 0 | 2 | 0 | 0 | 0 | 0 | 0 | 0 | 0 | 4 | 1 |
| `wireAnchorTags` | 585 | C3 | method | 0 | 0 | 1 | 0 | 0 | 0 | 0 | 0 | 0 | 0 | 0 | 0 |
| `wireHeldByOther` | 1971 | C6 | method | 2 | 0 | 0 | 0 | 0 | 0 | 0 | 0 | 0 | 0 | 0 | 0 |
| `wireHolder` | 1975 | C6 | method | 4 | 0 | 0 | 0 | 0 | 0 | 0 | 0 | 0 | 0 | 0 | 0 |
| **sum** | | | | 262 | 0 | 76 | 0 | 53 | 104 | 135 | 56 | 130 | 0 | 1922 | 103 |

### Callers of public members of `EncryptionKeepKeys (extension, part file)` (4 members queried)

| member | line | concern | kind | msg lib | box svc | ConnProv | contacts | dev link/list | other providers | UI | utils/main | provider file | service file | tests | doc-comment refs |
|---|---|---|---|---|---|---|---|---|---|---|---|---|---|---|---|
| `continueWithoutWords` | 50 | C5 | method | 0 | 0 | 0 | 0 | 0 | 0 | 1 | 0 | 0 | 0 | 5 | 1 |
| `finishKeepKeys` | 63 | C5 | method | 0 | 0 | 0 | 0 | 0 | 0 | 3 | 0 | 0 | 0 | 2 | 1 |
| `holdOwedEnrolmentOffer` | 79 | C5 | method | 0 | 0 | 1 | 0 | 0 | 0 | 0 | 0 | 0 | 0 | 2 | 0 |
| `restoreKeptKeys` | 104 | C5 | method | 0 | 0 | 0 | 0 | 0 | 0 | 1 | 0 | 0 | 0 | 27 | 2 |
| **sum** | | | | 0 | 0 | 1 | 0 | 0 | 0 | 5 | 0 | 0 | 0 | 36 | 4 |

## 7. Persisted names per concern

Two handles (`encryption_service.dart`):
- **`_storage`** (`DualStorage`, `:183`; class `signal_stores.dart:54`). Web (`_useWeb`, `signal_stores.dart:105`, branches `:159-183`): localStorage through `SharedPreferencesAsync`, key prefix `sig_` (`:94`), values sealed as `fpsig1:` envelopes (`sealed_sig_envelope.dart:52`) when the sealed store opens. Native: `flutter_secure_storage` (class doc `encryption_service.dart:176-182`).
- **`_sharedPrefs`** (`ContentKv`, `:248-262`). Android: `NativeContentStore` (`native_content_store.dart:67`) over SQLCipher file `fp_content.db` (`content_db.dart:121`), tables `ContentRecords` and `ContentMetaRows` (`content_db.dart:17`, `:36`), four families sealed per row (`native_content_store.dart:126-131`). Web: `SealedWebContentKv` (`sealed_web_content_kv.dart:49`) over localStorage, `fps1:` envelopes (`sealed_web_envelope.dart:28`) for the families in `_familyKey` (`sealed_web_content_kv.dart:96-98`). Desktop and the test VM: `PrefsContentKv` (`content_kv.dart:87`; opener `content_kv_opener_io.dart:38-41`).

| concern | key / prefix (literal) | defined at | handle | sealed per row: Android / web |
|---|---|---|---|---|
| C1 | `e2e_<uid>_session_<peer>_<device>` | `signal_stores.dart:1033` | `_storage` | Keystore / `fpsig1:` |
| C1 | `e2e_<uid>_session_rebuild_v1` | `encryption_service.dart:1709` | ContentKv | no / no |
| C2 | `e2e_<uid>_pre_key_<id>` | `signal_stores.dart:942-965` | `_storage` | |
| C2 | `e2e_<uid>_signed_pre_key_<id>` | `signal_stores.dart:979-1021` | `_storage` | |
| C2 | `e2e_<uid>_next_pre_key_id` | `encryption_service.dart:3162`, `:3620`, `:3650`, `:2677`, `:3084` | `_storage` | |
| C2 | `e2e_<uid>_setup_complete` | `encryption_service.dart:3182`, `:2700`, `:3102`, `:2860` | `_storage` | |
| C3 | `e2e_<uid>_identity_record_v1`, `…identity_key_pair`, `…registration_id` | `signal_stores.dart:415-417` | `_storage` | |
| C3 | `e2e_<uid>_trusted_identity_<peer>_<device>` | `signal_stores.dart:515` | `_storage` | |
| C3 | `e2e_<uid>_account_identity_<peer>` | `signal_stores.dart:525` | `_storage` | |
| C3 | `e2e_<uid>_pending_account_identity_<peer>` | `signal_stores.dart:753` | `_storage` | |
| C3 | `e2e_<uid>_peer_identity_changed_v1` | `encryption_service.dart:426` | ContentKv | no / no |
| C3 | `e2e_<uid>_peer_key_change_notes_v1` | `:446` | ContentKv | no / no |
| C3 | `e2e_<uid>_peer_key_change_log_v1` | `:467` | ContentKv | no / no |
| C3 | `e2e_<uid>_peer_verified_v1` | `:476` | ContentKv | no / no |
| C3 | `e2e_<uid>_own_identity_replaced_v1`, `…_seen_v1`, `e2e_<uid>_own_publish_unacked_v1`, `e2e_<uid>_own_identity_since_v1` | `:1332`, `:1344`, `:1353`, `:1366` | ContentKv | no / no |
| C4 | `e2e_<uid>_devicelist_pins_v1` | `:1814` | ContentKv | no / no |
| C4 | `e2e_<uid>_boxlists_v1` | `:1914` | ContentKv | no / yes |
| C4 | `e2e_<uid>_material_device_v1` | `:4111` (read `:4146`) | `_storage` | |
| C5 | `e2e_<uid>_link_unsettled_v1` | `:4116` (read `:2127`) | `_storage` | |
| C5 | `e2e_<uid>_dak_pub_v1` | `:2684`, `:3076` | `_storage` | |
| C6 | `e2e_<uid>_decrypted_<id>` | `:6943` | ContentKv (+ legacy rows in `_storage`, `:4600`) | yes / yes |
| C6 | `e2e_<uid>_decrypt_raw_v1_<id>` | `:6949` | ContentKv | yes / yes |
| C6 | `e2e_<uid>_pendsend_v1_<ct or token>` (no longer written; pruned, `e2e-invariants.md:23`) | `:6776` | ContentKv | yes / yes |
| C6 | `e2e_<uid>_retired_v1` | `:6073` | ContentKv | no / no |
| C6 | `e2e_<uid>_ledger_v1` | `:6156` | ContentKv | no / no |
| C6 | `e2e_<uid>_retention_epoch_v1` | `:4910` | ContentKv | no / no |
| C6 | `e2e_<uid>_purge_pending_v1`, `e2e_<uid>_purge_amnesty_v1` | `:6545`, `:6642` | ContentKv | no / no |
| C7 | `e2e_<uid>_boxunsent_v1_<tempId>` | `:5835` | ContentKv | yes / yes |
| C7 | `e2e_<uid>_boxdel_v1` (tombstones) | `:5206` | ContentKv | no / yes |
| C7 | `e2e_<uid>_boxseen_v1` (seen marks) | `:5371` | ContentKv | no / yes |
| C7 | `e2e_<uid>_boxowed_v1` (owed receipts) | `:5492` | ContentKv | no / yes |
| C7 | `e2e_<uid>_boxact_v1` (parked actions) | `:5646` | ContentKv | no / yes |
| C8 | `fp_content_db_key_v1`, `fp_content_key_<kid>`, `fp_sig_key_<kid>`; wrapped form `fpwk1:` | `content_key_manager.dart:60-62`, `content_key_wrap.dart:47` | secure storage (`ContentKeyManager`) | |

"Sealed per row" comes from the two regexes cited above (`native_content_store.dart:126-131`, `sealed_web_content_kv.dart:96-98`); on Android every row is additionally inside the SQLCipher file. The web `_familyKey` also lists families this class does not own (`contact_v1_`, `boxreq_v1`, `boxin_v1_`, `boxsib_v1`, `boxntf_v1`, `boxalive_v1`, `boxlook_v1`, `boxgone_v1`: `ContactStore`, which receives this store through `contentKv`, `encryption_service.dart:268`).

Web Lock names (not storage, but persistent identifiers shared between tabs): `fireplace-e2e-session-<uid>-<peer>[-d<n>]`, `-prekeys-`, `-raw-replay-`, `-reset-mint-`, `-link-`, `-boxdel-`, `-boxseen-`, `-boxowed-`, `-boxact-`, `-boxunsent-`, `-retired-`, `-ledger-`, `-purge-backlog-` (lines in section 4).

## 8. Tests per concern

Method: for every test file, search for the public member names of each concern (word match; names shorter than 7 characters and the generic `encrypt`, `decrypt`, `dispose`, `clearAll`, `initialize`, `getDecryptedContent`, `hasSession`, `isInitialized` left out), and count lines starting with `test(`, `testWidgets(` or `patrolTest(`. A file counts for every concern it names, so the columns overlap and are not additive. Service and provider share many member names, so a hit does not say which class is exercised. Nothing was run.

| concern | files naming ≥1 public member | `test(`/`testWidgets(` in them | files naming ≥3 distinct public members | tests in them | top files (distinct member names, tests) |
|---|---|---|---|---|---|
| C1 | 51 | 840 | 16 | 250 | `test/providers/encryption_provider_test.dart` (6, 16); `test/support/box_send_harness.dart` (5, 0); `test/services/encryption_service_per_device_test.dart` (4, 7); `test/providers/peer_recovery_durability_test.dart` (4, 17) |
| C2 | 51 | 736 | 5 | 162 | `test/providers/encryption_provider_test.dart` (4, 16); `test/services/encryption_service_per_device_test.dart` (3, 7); `test/providers/messaging_provider_box_friend_crossing_test.dart` (3, 84); `test/providers/identity_reset_spend_test.dart` (3, 7) |
| C3 | 83 | 1270 | 30 | 547 | `test/services/encryption_auto_accept_unverified_test.dart` (19, 29); `test/providers/messaging_provider_box_friend_crossing_test.dart` (19, 84); `test/screens/chat_detail_identity_row_test.dart` (12, 27); `test/providers/messaging_provider_box_test.dart` (12, 57) |
| C4 | 50 | 854 | 27 | 588 | `test/providers/messaging_provider_box_lists_test.dart` (13, 13); `test/providers/messaging_provider_box_first_contact_test.dart` (13, 48); `test/providers/messaging_provider_box_friend_crossing_test.dart` (10, 84); `test/providers/connection_provider_box_test.dart` (9, 42) |
| C5 | 70 | 959 | 40 | 504 | `test/providers/encryption_provider_keep_keys_test.dart` (18, 31); `test/providers/encryption_provider_restore_test.dart` (14, 21); `test/screens/keep_keys_words_screen_test.dart` (12, 12); `test/providers/encryption_provider_identity_reset_test.dart` (11, 48) |
| C6 | 44 | 835 | 16 | 364 | `test/services/encryption_service_decrypt_ledger_test.dart` (12, 16); `test/services/encryption_service_content_cache_test.dart` (12, 34); `test/services/encryption_service_stale_account_test.dart` (11, 2); `test/providers/encryption_provider_purge_account_switch_test.dart` (11, 8) |
| C7 | 14 | 434 | 4 | 65 | `test/services/encryption_service_box_state_test.dart` (12, 26); `test/services/encryption_service_box_unsent_test.dart` (7, 11); `test/services/encryption_service_box_rows_test.dart` (6, 6); `test/providers/messaging_provider_box_pump_test.dart` (3, 22) |
| C8 | 5 | 70 | 0 | 0 | `test/providers/encryption_provider_account_switch_test.dart` (2, 5); `test/providers/contact_store_hydration_test.dart` (2, 9); `test/services/encryption_service_revoke_for_lock_test.dart` (1, 4); `test/providers/encryption_provider_recovery_enrol_test.dart` (1, 10) |
| C9 | 107 | 1555 | 20 | 355 | `test/providers/contact_store_hydration_test.dart` (5, 9); `test/services/encryption_service_identity_guard_test.dart` (4, 10); `test/providers/keep_keys_old_server_rebind_test.dart` (4, 1); `test/providers/encryption_provider_clear_keys_test.dart` (4, 2) |
| C10a | 66 | 981 | 0 | 0 | `test/providers/messaging_provider_box_friend_crossing_test.dart` (2, 84); `test/providers/encryption_provider_test.dart` (2, 16); `test/providers/encryption_provider_keep_keys_test.dart` (2, 31); `test/widgets/link_restore_section_test.dart` (1, 3) |
| C10b | 13 | 302 | 1 | 4 | `test/services/encryption_service_revoke_for_lock_test.dart` (3, 4); `test/services/encryption_service_wire_claims_test.dart` (2, 4); `test/services/encryption_service_own_replaced_unlock_test.dart` (2, 5); `test/services/encryption_service_content_cache_test.dart` (2, 34) |

Test files scanned: 435 (`frontend/test`, `frontend/integration_test`, `frontend/test_e2e`), 4476 `test(`/`testWidgets(`/`patrolTest(` calls in total; 180 files name at least one public member of the two classes.

Files named after the layer (`encryption_service_*`, `encryption_provider_*`, `test/services/encryption/*`, `signal_stores`, `sealed_*`, `native_content_store*`, `content_key*`, `e2e_*`, identity/keep-keys files): 69 files, 725 tests (`tools/enc/tests.py` output). Of these, the three C7-named service files hold 43 tests (`encryption_service_box_state_test.dart` 26, `_box_unsent_test.dart` 11, `_box_rows_test.dart` 6). `test/services/encryption/libsignal_known_answer_test.dart` 12 and `libsignal_trial_decrypt_test.dart` 1 cover the vendored library (`PATCHES.md` §2.3, §3).

## 9. Growth

`git show <sha>:<path> | wc -l`:

| commit | date | what | `encryption_service.dart` | `encryption_provider.dart` | `keep_keys.dart` |
|---|---|---|---|---|---|
| `ff4e9146` | 2026-11-23 | 0.2.93 (as named in the task) | 5,737 | 4,101 | absent |
| `32dc6cf0` | 2026-11-24 | 0.2.100 | 5,768 | 4,052 | absent |
| `68e3dfd9` | 2026-12-01 | 0.2.116 | 7,249 | 4,609 | 305 |
| `e884a6c0` | 2026-12-02 | 0.2.120 | 7,254 | 4,631 | 305 |
| `20abf630` (HEAD) | 2026-12-15 | 0.2.128 per the baton | 7,254 | 4,705 | 305 |

No commit subject matches `release: 0.2.116` or `release: 0.2.120` (`git log --oneline --grep`); the commits used are `68e3dfd9` "0.2.116: goodbye only after the server deleted the account (#322…)" and `e884a6c0` "fix: a chat screen shows and sends into its own chat (0.2.120) (#338)".

`git log 32dc6cf0..HEAD -- <the three files>`: 12 commits. Added lines per concern = each added line (`git diff -U0`) mapped to its enclosing class member at that commit (regex member finder, not LSP) and that member's concern at HEAD by name; `?` = a line outside any member found that way (top-level types, or a member since renamed or removed). Sums check: service +1,755 −269 = +1,486; provider +818 −165 = +653.

| commit | date | subject (cut) | service +/− | provider +/− | part +/− | added lines by concern (service) | added lines by concern (provider) |
|---|---|---|---|---|---|---|---|
| `34cb4669` | 2026-11-25 | fix: second-pass audit batch (lock-screen reads, identity pin, recover | +58/−28 | +98/−76 | - | C3:51 C9:5 C1:2 | C9:51 C5:43 C8:3 C2:1 |
| `8c963615` | 2026-11-26 | fix: third-pass audit batch (note sheet, fullscreen video, voice retry | +91/−23 | +80/−22 | - | C9:63 C6:28 | C6:68 C9:12 |
| `f9bae96d` | 2026-11-26 | fix: fourth audit batch (failed link rollback, key-replaced warning, s | +262/−60 | +10/−4 | - | C5:113 C3:69 C9:49 C1:22 C6:9 | C3:10 |
| `5b4f2db3` | 2026-11-26 | fix: P3 batch (65 audit rows) + typed link code, 0.2.110 (#316) | +126/−98 | +77/−35 | - | C6:64 C7:52 ?:5 C5:3 C9:2 | C4:60 C9:6 C2:6 C5:3 C1:2 |
| `b4cf319a` | 2026-11-26 | fix: batch 13 (composer rows, About length, account-gone sign-out, lin | +61/−7 | +2/−2 | - | C9:31 C5:26 ?:4 | C9:2 |
| `04ee2b1c` | 2026-11-28 | feat(keychange): calm line + one tap + send gate for a friend's new ke | +747/−33 | +243/−1 | - | C3:491 C1:98 C7:81 ?:64 C9:11 C6:2 | C3:166 C9:40 C7:17 C1:10 ?:7 C4:3 |
| `acf5c894` | 2026-11-28 | feat(ticks): honest delivery ticks - arrival confirmation for everyone | +263/−15 | +29/−0 | - | C7:223 C6:31 ?:9 | C7:23 C6:6 |
| `7712d1f0` | 2026-11-29 | Account lock on by default on Android and installed web; the 12 words  | +140/−3 | +160/−2 | +305/−0 | C5:104 ?:20 C9:16 | C5:70 C3:41 C9:37 C2:10 ?:2 |
| `9beca299` | 2026-12-02 | fix: eight open P2 audit rows (0.2.117) (#328) | +7/−2 | +30/−8 | - | C9:7 | C5:30 |
| `97a4b377` | 2026-12-07 | diag: read-only probe of the web secure store (0.2.121) (#340) | - | +25/−0 | - | - | C10a:24 ?:1 |
| `70d6a830` | 2026-12-14 | fix(privacy): per-account voice cache; account delete wipes local audi | - | +36/−13 | - | - | C9:24 C6:11 ?:1 |
| `19cfe209` | 2026-12-15 | Privacy audit fixes 2026-12-14: box coarse times + dead-sid oracle, go | - | +28/−2 | - | - | C1:17 C9:10 ?:1 |
| **sum of added lines** | | | | | | C3:611 C7:356 C5:246 C9:184 C6:134 C1:122 ?:102 | C3:217 C9:182 C5:146 C6:85 C4:63 C7:40 C1:29 C10a:24 C2:17 ?:12 C8:3 |

## 10. Known open weaknesses, re-checked at HEAD

| id | still present? | evidence at HEAD |
|---|---|---|
| ENC-01 (plaintext lost if the process dies between the ratchet store and the replay write) | yes | the vendored cipher stores the advanced session inside `decrypt`/`decryptFromSignal` (`session_cipher.dart:115`, `:151`) before it returns; `EncryptionService.decrypt` writes the replay row only after `_decryptSerialized` returned (`encryption_service.dart:3553-3560`). The library's callback is called without `await` (`session_cipher.dart:111-113`, `:147-149`) and the service uses the entry points that take none (`encryption_service.dart:3585`, `:3587-3589`). Not exercised (no test run) |
| ENC-02 (a `removePreKey` failure after the session store loses the message) | yes, by structure | `session_cipher.dart:115` `storeSession`, then `:117-118` `removePreKey`; `SecurePreKeyStore.removePreKey` is a bare `_storage.delete` with no catch (`signal_stores.dart:963-966`); a throw leaves `_decryptSerialized` (`encryption_service.dart:3585`) and skips the replay write (`:3558-3560`). Not exercised |
| ENC-19 (`_sessionTails` never pruned, survives an account switch) | yes | only write is `:3437`; no `remove`/`clear` (`rg`: 2468, 3432, 3437); absent from `_forgetAccountRam` (`:2535-2549`) and from `clearAllKeys` (`:6889-6897`). `_encryptInFlight` is pruned (`:3488-3494`) |
| ENC-20 (raw-replay prune can evict a row whose record is not yet proven) | yes | `_pruneRawDecryptedContent` (`:6972-6989`) keeps the 40 highest ids per range (`_rawDecryptedContentCacheLimit = 40`, `:6950`) and checks nothing else; it runs after every successful replay write (`:4248`) |
| EC-15 remaining fields | yes, all five | `_ownIdentityReplacedAt` `:1325`, `_ownIdentityReplacedSeenAt` `:1341`, `_ownPublishUnacknowledged` `:1350`: no reset; overwritten by the loader inside a `try` with an empty `catch` (`:1594-1606`). `_ownIdentitySince` `:1362`: now nulled before the read (`:1593`). `_provisionalIdentityAdopted` `:373`: no reset on account change (writes `:2649`, `:2727`, `:2764`, `:2791`) |
| EC-16 remaining (an adopt running across an account change writes the old account back) | yes, by structure | `adoptProvisionedIdentity` assigns `_userId = userId` at `:2641` and `adoptRestoredIdentity` at `:3054`; neither range (`:2579-2709`, `:2963-3110`) contains a `_staleAccount(` call (call sites: 4824, 5268, 6091, 6293, 6520, 6571, 6630, 6720). Whether logout aborts an open ceremony: not checked. The CONT-03 send marker is outside this slice |
| "B3 has one layer" (`signal-grade-gap.md:87`) | yes | `EncryptionService.decrypt` (`:3528-3563`) and provider `decrypt` (`encryption_provider.dart:508-527`) compare no identity. `isTrustedIdentity` returns true for any non-null key and stages a differing one (`signal_stores.dart:692-747`: null check `:697`, unchanged key `:706-709`, `saveIdentity` `:727`, staged candidate `:737-744`, `return true` `:746`). The staged key reaches `_demoteLocalDetection` (`encryption_service.dart:2037`, `:767-776`) and `_demoteKeyChangeIfMuted` (`:727-761`), which acknowledges it (`:754-759`) unless warnings are on (`:731`), the peer is held (`:734`) or verified (`:737`). The hold is the messaging library's `friendFrameIdentity` call before each decrypt (section 5, #11). A test that fails when a new decrypt caller skips the gate: none identified (4 test files name `holdForeignFrame` or `friendFrameIdentity`; their bodies were not read) |

## Appendix: member inventory

### Inventory: `EncryptionService` (`frontend/lib/services/encryption_service.dart:156-7110`, 367 members)

`lines` = the member's own LSP range. `ext` = `lines` plus the doc comments and blank lines between the previous member's end and this member's start (what the concern tables sum). `lib` = count of vendored-library type names in the body (comments stripped); `sig` = references to the four Signal stores or `_storage`; `kv` = references to the content-store handle.

| member | kind | vis | range | lines | ext | concern | lib | sig | kv |
|---|---|---|---|---|---|---|---|---|---|
| `EncryptionService` | ctor | public | 157-167 | 11 | 11 | C9 | 0 | 0 | 0 |
| `_preKeyBatchSize` | field | private | 170-170 | 1 | 3 | C2 | 0 | 0 | 0 |
| `_initialPreKeyBatchSize` | field | private | 173-173 | 1 | 3 | C2 | 0 | 0 | 0 |
| `_deviceId` | field | private | 174-174 | 1 | 1 | C1 | 0 | 0 | 0 |
| `_storage` | field | private | 183-185 | 3 | 11 | C10a | 0 | 1 | 0 |
| `debugSetDualStorage` | method | public | 192-194 | 3 | 9 | C10a | 0 | 1 | 0 |
| `_identityStore` | field | private | 196-196 | 1 | 2 | C3 | 0 | 1 | 0 |
| `_preKeyStore` | field | private | 197-197 | 1 | 1 | C2 | 0 | 1 | 0 |
| `_signedPreKeyStore` | field | private | 198-198 | 1 | 1 | C2 | 0 | 1 | 0 |
| `_sessionStore` | field | private | 199-199 | 1 | 1 | C1 | 0 | 1 | 0 |
| `debugIdentityStore` | property | public | 205-205 | 1 | 6 | C3 | 0 | 1 | 0 |
| `_cipherSessionStore` | field | private | 210-210 | 1 | 5 | C1 | 1 | 1 | 0 |
| `_initialized` | field | private | 212-212 | 1 | 2 | C9 | 0 | 0 | 0 |
| `isInitialized` | property | public | 213-213 | 1 | 1 | C9 | 0 | 0 | 0 |
| `_userId` | field | private | 215-215 | 1 | 2 | C9 | 0 | 0 | 0 |
| `activeUserId` | property | public | 220-220 | 1 | 5 | C9 | 0 | 0 | 0 |
| `_staleAccount` | method | private | 226-226 | 1 | 6 | C9 | 0 | 0 | 0 |
| `_prefs` | field | private | 236-236 | 1 | 10 | C10b | 0 | 0 | 2 |
| `_prefsOpening` | field | private | 237-237 | 1 | 1 | C10b | 0 | 0 | 1 |
| `_sharedPrefs` | property | private | 248-262 | 15 | 25 | C10b | 0 | 0 | 4 |
| `contentKv` | property | public | 268-268 | 1 | 6 | C10b | 0 | 0 | 3 |
| `_reloadPrefsForCrossContext` | method | private | 270-270 | 1 | 2 | C10b | 0 | 0 | 1 |
| `debugSetContentKv` | method | public | 275-278 | 4 | 8 | C10b | 0 | 0 | 2 |
| `debugSetContentKvOpener` | method | public | 287-291 | 5 | 13 | C10b | 0 | 0 | 2 |
| `_kvOpener` | field | private | 293-293 | 1 | 2 | C10b | 0 | 0 | 1 |
| `_authoritativeSnapshot` | method | private | 319-320 | 2 | 27 | C10b | 0 | 0 | 2 |
| `_rawRecord` | method | private | 324-332 | 9 | 12 | C10b | 0 | 0 | 2 |
| `_recordKeys` | method | private | 335-339 | 5 | 7 | C10b | 0 | 0 | 2 |
| `_decryptedContentCacheLimit` | field | private | 341-341 | 1 | 2 | C6 | 0 | 0 | 0 |
| `_sessionCrossContextLock` | field | private | 342-342 | 1 | 1 | C1 | 0 | 0 | 0 |
| `_scanSkippedDiagRecorded` | field | private | 348-348 | 1 | 6 | C6 | 0 | 0 | 0 |
| `debugWrapSessionStore` | method | public | 355-357 | 3 | 9 | C1 | 2 | 2 | 0 |
| `needsKeyUpload` | field | public | 360-360 | 1 | 3 | C2 | 0 | 0 | 0 |
| `identityMinted` | field | public | 365-365 | 1 | 5 | C3 | 0 | 0 | 0 |
| `_keysForUpload` | field | private | 368-368 | 1 | 3 | C2 | 0 | 0 | 0 |
| `_provisionalIdentityAdopted` | field | private | 373-373 | 1 | 5 | C5 | 0 | 0 | 0 |
| `_releaseLinkHold` | field | private | 378-378 | 1 | 5 | C5 | 0 | 0 | 0 |
| `_holdLink` | field | private | 379-379 | 1 | 1 | C5 | 0 | 0 | 0 |
| `_runLinkLockIfAvailable` | field | private | 380-380 | 1 | 1 | C5 | 0 | 0 | 0 |
| `_linkLockName` | method | private | 384-384 | 1 | 4 | C5 | 0 | 0 | 0 |
| `_releaseLinkLock` | method | private | 386-390 | 5 | 6 | C5 | 0 | 0 | 0 |
| `_peersWithChangedIdentity` | field | private | 402-402 | 1 | 12 | C3 | 0 | 0 | 0 |
| `peersWithChangedIdentity` | property | public | 403-404 | 2 | 2 | C3 | 0 | 0 | 0 |
| `_peersRefusedIdentity` | field | private | 413-413 | 1 | 9 | C3 | 0 | 0 | 0 |
| `peersRefusedIdentity` | property | public | 414-414 | 1 | 1 | C3 | 0 | 0 | 0 |
| `_peersHeldForIdentity` | field | private | 420-420 | 1 | 6 | C3 | 0 | 0 | 0 |
| `peersHeldForIdentity` | property | public | 421-421 | 1 | 1 | C3 | 0 | 0 | 0 |
| `_identityChangedCap` | field | private | 423-423 | 1 | 2 | C3 | 0 | 0 | 0 |
| `_identityChangedKey` | method | private | 425-426 | 2 | 3 | C3 | 0 | 0 | 0 |
| `onPeerIdentityChanged` | field | public | 429-429 | 1 | 3 | C3 | 0 | 0 | 0 |
| `keyChangeWarnings` | field | public | 434-434 | 1 | 5 | C3 | 0 | 0 | 0 |
| `_peerKeyChangeNotes` | field | private | 441-441 | 1 | 7 | C3 | 0 | 0 | 0 |
| `peerKeyChangeNotes` | property | public | 442-443 | 2 | 2 | C3 | 0 | 0 | 0 |
| `_keyChangeNotesKey` | method | private | 445-446 | 2 | 3 | C3 | 0 | 0 | 0 |
| `_keyChangeLog` | field | private | 456-456 | 1 | 10 | C3 | 0 | 0 | 0 |
| `_keyChangeLogPerPeer` | field | private | 460-460 | 1 | 4 | C3 | 0 | 0 | 0 |
| `_keyChangeLogHead` | field | private | 461-461 | 1 | 1 | C3 | 0 | 0 | 0 |
| `keyChangeLogOf` | method | public | 464-465 | 2 | 4 | C3 | 0 | 0 | 0 |
| `_keyChangeLogKey` | method | private | 467-467 | 1 | 2 | C3 | 0 | 0 | 0 |
| `_peerVerified` | field | private | 474-474 | 1 | 7 | C3 | 0 | 0 | 0 |
| `_peerVerifiedKey` | method | private | 476-476 | 1 | 2 | C3 | 0 | 0 | 0 |
| `onPeerAutoAccepted` | field | public | 482-482 | 1 | 6 | C3 | 0 | 0 | 0 |
| `knownAddressesOf` | field | public | 487-487 | 1 | 5 | C3 | 0 | 0 | 0 |
| `onBeforeAnchorMoves` | field | public | 497-497 | 1 | 10 | C3 | 0 | 0 | 0 |
| `onAccountAnchorPinned` | field | public | 502-502 | 1 | 5 | C3 | 0 | 0 | 0 |
| `debugBeforeAutoAcceptSwap` | field | public | 507-507 | 1 | 5 | C3 | 0 | 0 | 0 |
| `debugAfterAutoAcceptDecision` | field | public | 512-512 | 1 | 5 | C3 | 0 | 0 | 0 |
| `_appendKeyChange` | method | private | 514-522 | 9 | 10 | C3 | 0 | 0 | 0 |
| `isPeerVerified` | method | public | 526-537 | 12 | 15 | C3 | 0 | 0 | 0 |
| `markPeerVerified` | method | public | 543-555 | 13 | 18 | C3 | 0 | 0 | 0 |
| `_persistPeerVerified` | method | private | 557-587 | 31 | 32 | C3 | 0 | 0 | 1 |
| `_peerVerifiedUnreadable` | field | private | 592-592 | 1 | 5 | C3 | 0 | 0 | 0 |
| `_loadPeerVerified` | method | private | 594-615 | 22 | 23 | C3 | 0 | 0 | 1 |
| `_refreshPeerVerified` | method | private | 618-625 | 8 | 10 | C3 | 0 | 0 | 1 |
| `_mergeStoredKeyChangeLog` | method | private | 630-653 | 24 | 28 | C3 | 0 | 0 | 1 |
| `_persistKeyChangeLog` | method | private | 655-677 | 23 | 24 | C3 | 0 | 0 | 1 |
| `_loadKeyChangeLog` | method | private | 679-695 | 17 | 18 | C3 | 0 | 0 | 1 |
| `forgetKeyChangeLog` | method | public | 699-708 | 10 | 13 | C3 | 0 | 0 | 0 |
| `_demoteKeyChangeIfMuted` | method | private | 727-761 | 35 | 53 | C3 | 0 | 0 | 0 |
| `_demoteLocalDetection` | method | private | 767-776 | 10 | 15 | C3 | 0 | 1 | 0 |
| `_autoAcceptUnverified` | method | private | 796-883 | 88 | 107 | C3 | 1 | 3 | 0 |
| `_peersCalmHeld` | field | private | 888-888 | 1 | 5 | C3 | 0 | 0 | 0 |
| `peersCalmHeld` | property | public | 889-889 | 1 | 1 | C3 | 0 | 0 | 0 |
| `calmHoldEligible` | method | public | 896-906 | 11 | 17 | C3 | 0 | 0 | 0 |
| `holdCalm` | method | public | 909-913 | 5 | 7 | C3 | 0 | 0 | 0 |
| `releaseCalm` | method | public | 917-922 | 6 | 9 | C3 | 0 | 0 | 0 |
| `bundleProvesIdentity` | method | public | 927-940 | 14 | 18 | C3 | 1 | 0 | 0 |
| `_signedPreKeyVerifies` | method | private | 945-962 | 18 | 22 | C3 | 3 | 0 | 0 |
| `_persistKeyChangeNotes` | method | private | 964-980 | 17 | 18 | C3 | 0 | 0 | 1 |
| `_loadKeyChangeNotes` | method | private | 982-1001 | 20 | 21 | C3 | 0 | 0 | 1 |
| `dismissPeerKeyChangeNote` | method | public | 1010-1018 | 9 | 17 | C3 | 0 | 0 | 0 |
| `acknowledgePeerIdentity` | method | public | 1042-1163 | 122 | 145 | C3 | 0 | 5 | 0 |
| `holdForeignFrame` | method | public | 1173-1199 | 27 | 36 | C3 | 1 | 2 | 0 |
| `recordPeerIdentityChangedFromServer` | method | public | 1207-1244 | 38 | 45 | C3 | 0 | 0 | 0 |
| `_recordAccountIdentityRefusal` | method | private | 1261-1302 | 42 | 58 | C3 | 1 | 2 | 0 |
| `_hasPinnedAccountIdentity` | method | private | 1309-1317 | 9 | 15 | C3 | 0 | 1 | 0 |
| `_ownIdentityReplacedAt` | field | private | 1325-1325 | 1 | 8 | C3 | 0 | 0 | 0 |
| `ownIdentityReplacedAt` | property | public | 1326-1326 | 1 | 1 | C3 | 0 | 0 | 0 |
| `onOwnIdentityReplaced` | field | public | 1329-1329 | 1 | 3 | C3 | 0 | 0 | 0 |
| `_ownIdentityReplacedKey` | method | private | 1331-1332 | 2 | 3 | C3 | 0 | 0 | 0 |
| `_ownIdentityReplacedSeenAt` | field | private | 1341-1341 | 1 | 9 | C3 | 0 | 0 | 0 |
| `_ownIdentityReplacedSeenKey` | method | private | 1343-1344 | 2 | 3 | C3 | 0 | 0 | 0 |
| `_ownPublishUnacknowledged` | field | private | 1350-1350 | 1 | 6 | C3 | 0 | 0 | 0 |
| `_ownPublishUnackKey` | method | private | 1352-1353 | 2 | 3 | C3 | 0 | 0 | 0 |
| `_ownIdentitySince` | field | private | 1362-1362 | 1 | 9 | C3 | 0 | 0 | 0 |
| `ownIdentitySince` | property | public | 1363-1363 | 1 | 1 | C3 | 0 | 0 | 0 |
| `_ownIdentitySinceKey` | method | private | 1365-1366 | 2 | 3 | C3 | 0 | 0 | 0 |
| `_maxServerInstantSkew` | field | private | 1370-1370 | 1 | 4 | C3 | 0 | 0 | 0 |
| `normalizeServerInstant` | method | public | 1378-1387 | 10 | 17 | C3 | 0 | 0 | 0 |
| `_ownReplacedWhileLocked` | field | private | 1394-1394 | 1 | 7 | C3 | 0 | 0 | 0 |
| `_ownAlarmLoaded` | field | private | 1401-1401 | 1 | 7 | C3 | 0 | 0 | 0 |
| `_ownReplacedFromServerHeld` | field | private | 1404-1404 | 1 | 3 | C3 | 0 | 0 | 0 |
| `_releaseHeldOwnReplaced` | method | private | 1406-1415 | 10 | 11 | C3 | 0 | 0 | 0 |
| `recordOwnIdentityReplaced` | method | public | 1417-1437 | 21 | 22 | C3 | 0 | 0 | 1 |
| `recordOwnIdentityReplacedFromServer` | method | public | 1459-1522 | 64 | 85 | C3 | 0 | 0 | 0 |
| `_ownPublishedIdentityBase64` | method | private | 1528-1536 | 9 | 14 | C3 | 0 | 1 | 0 |
| `markOwnIdentityPublished` | method | public | 1554-1562 | 9 | 26 | C3 | 0 | 0 | 1 |
| `_clearOwnPublishUnacknowledged` | method | private | 1564-1572 | 9 | 10 | C3 | 0 | 0 | 1 |
| `dismissOwnIdentityReplaced` | method | public | 1574-1588 | 15 | 16 | C3 | 0 | 0 | 1 |
| `_loadOwnIdentityReplaced` | method | private | 1590-1619 | 30 | 31 | C3 | 0 | 0 | 1 |
| `_advanceOwnIdentitySince` | method | private | 1624-1635 | 12 | 16 | C3 | 0 | 0 | 1 |
| `_retractOwnRowAlarm` | method | private | 1644-1654 | 11 | 19 | C3 | 0 | 0 | 0 |
| `_persistIdentityChanged` | method | private | 1656-1675 | 20 | 21 | C3 | 0 | 0 | 1 |
| `_loadIdentityChanged` | method | private | 1677-1687 | 11 | 12 | C3 | 0 | 0 | 1 |
| `_pendingSessionRebuilds` | field | private | 1705-1705 | 1 | 18 | C1 | 0 | 0 | 0 |
| `_sessionRebuildCap` | field | private | 1707-1707 | 1 | 2 | C1 | 0 | 0 | 0 |
| `_sessionRebuildKey` | method | private | 1709-1709 | 1 | 2 | C1 | 0 | 0 | 0 |
| `_rebuildEntry` | method | private | 1711-1711 | 1 | 2 | C1 | 0 | 0 | 0 |
| `pendingSessionRebuilds` | property | public | 1714-1725 | 12 | 14 | C1 | 0 | 0 | 0 |
| `recordSessionRebuilds` | method | public | 1738-1751 | 14 | 26 | C1 | 0 | 0 | 0 |
| `clearSessionRebuild` | method | public | 1754-1759 | 6 | 8 | C1 | 0 | 0 | 0 |
| `clearSessionRebuilds` | method | public | 1765-1774 | 10 | 15 | C1 | 0 | 0 | 0 |
| `_persistSessionRebuilds` | method | private | 1776-1787 | 12 | 13 | C1 | 0 | 0 | 1 |
| `_loadSessionRebuilds` | method | private | 1789-1798 | 10 | 11 | C1 | 0 | 0 | 1 |
| `_deviceListPins` | field | private | 1809-1809 | 1 | 11 | C4 | 0 | 0 | 0 |
| `deviceListPins` | property | public | 1812-1812 | 1 | 3 | C4 | 0 | 0 | 0 |
| `_deviceListPinsKey` | method | private | 1814-1814 | 1 | 2 | C4 | 0 | 0 | 0 |
| `recordDeviceListPin` | method | public | 1825-1844 | 20 | 30 | C4 | 0 | 0 | 1 |
| `_loadDeviceListPins` | method | private | 1862-1897 | 36 | 53 | C4 | 0 | 0 | 1 |
| `_peerDeviceLists` | field | private | 1910-1910 | 1 | 13 | C4 | 0 | 0 | 0 |
| `_boxListsReadyAtMs` | field | private | 1911-1911 | 1 | 1 | C4 | 0 | 0 | 0 |
| `_announcedOwnList` | field | private | 1912-1912 | 1 | 1 | C4 | 0 | 0 | 0 |
| `_peerDeviceListsKey` | method | private | 1914-1914 | 1 | 2 | C4 | 0 | 0 | 0 |
| `peerDeviceLists` | property | public | 1917-1918 | 2 | 4 | C4 | 0 | 0 | 0 |
| `boxListsReadyAtMs` | property | public | 1921-1921 | 1 | 3 | C4 | 0 | 0 | 0 |
| `announcedOwnList` | property | public | 1924-1924 | 1 | 3 | C4 | 0 | 0 | 0 |
| `recordPeerDeviceList` | method | public | 1929-1941 | 13 | 17 | C4 | 0 | 0 | 0 |
| `markBoxListsReady` | method | public | 1943-1946 | 4 | 5 | C4 | 0 | 0 | 0 |
| `recordAnnouncedOwnList` | method | public | 1948-1951 | 4 | 5 | C4 | 0 | 0 | 0 |
| `_writePeerDeviceLists` | method | private | 1953-1976 | 24 | 25 | C4 | 0 | 0 | 1 |
| `_loadPeerDeviceLists` | method | private | 1978-2011 | 34 | 35 | C4 | 0 | 0 | 1 |
| `_buildStores` | method | private | 2018-2047 | 30 | 36 | C9 | 0 | 10 | 0 |
| `initialize` | method | public | 2055-2071 | 17 | 24 | C9 | 0 | 0 | 0 |
| `_initialize` | method | private | 2073-2246 | 174 | 175 | C9 | 0 | 5 | 0 |
| `_mintForCompletedReset` | method | private | 2255-2273 | 19 | 27 | C5 | 0 | 1 | 0 |
| `disposeMismatchedMaterialForReset` | method | public | 2290-2321 | 32 | 48 | C5 | 0 | 0 | 0 |
| `_discardResidueAndMint` | method | private | 2323-2371 | 49 | 50 | C3 | 0 | 1 | 0 |
| `_hasPriorInstallResidue` | method | private | 2389-2412 | 24 | 41 | C9 | 0 | 1 | 0 |
| `_wipeSignalMaterial` | method | private | 2430-2460 | 31 | 48 | C9 | 0 | 2 | 0 |
| `_drainSessionOps` | method | private | 2467-2468 | 2 | 8 | C9 | 0 | 0 | 0 |
| `_wipeAccountNamespace` | method | private | 2487-2532 | 46 | 64 | C9 | 0 | 4 | 1 |
| `_forgetAccountRam` | method | private | 2535-2549 | 15 | 17 | C9 | 0 | 0 | 0 |
| `adoptProvisionedIdentity` | method | public | 2579-2709 | 131 | 160 | C5 | 6 | 10 | 0 |
| `_rollbackAdopt` | method | private | 2714-2730 | 17 | 21 | C5 | 0 | 1 | 0 |
| `_deleteAdoptedMaterial` | method | private | 2734-2754 | 21 | 24 | C5 | 0 | 3 | 0 |
| `settleProvisionedIdentity` | method | public | 2761-2767 | 7 | 13 | C5 | 0 | 1 | 0 |
| `discardProvisionedIdentity` | method | public | 2773-2794 | 22 | 27 | C5 | 0 | 0 | 0 |
| `identityKeyPairForLinking` | method | public | 2799-2804 | 6 | 10 | C5 | 1 | 1 | 0 |
| `exportIdentityForBackup` | method | public | 2811-2822 | 12 | 18 | C5 | 0 | 2 | 0 |
| `backupHoldsOwnIdentity` | method | public | 2830-2835 | 6 | 13 | C5 | 0 | 0 | 0 |
| `backupIdentityPublicKey` | method | public | 2840-2841 | 2 | 6 | C5 | 0 | 0 | 0 |
| `discardRestoredIdentity` | method | public | 2849-2869 | 21 | 28 | C5 | 0 | 2 | 0 |
| `markRestoreUnsettled` | method | public | 2881-2897 | 17 | 28 | C5 | 0 | 2 | 0 |
| `settleRestoredIdentity` | method | public | 2901-2907 | 7 | 10 | C5 | 0 | 1 | 0 |
| `releaseRestoreHold` | method | public | 2913-2915 | 3 | 8 | C5 | 0 | 0 | 0 |
| `markKeysPublished` | method | public | 2920-2923 | 4 | 8 | C5 | 0 | 0 | 0 |
| `_identityRecordPublicKey` | method | private | 2929-2940 | 12 | 17 | C5 | 1 | 0 | 0 |
| `adoptRestoredIdentity` | method | public | 2963-3110 | 148 | 170 | C5 | 4 | 12 | 0 |
| `signRestoreProof` | method | public | 3117-3132 | 16 | 22 | C5 | 1 | 1 | 0 |
| `getKeysForUpload` | method | public | 3135-3135 | 1 | 3 | C2 | 0 | 0 | 0 |
| `_generateKeys` | method | private | 3138-3183 | 46 | 48 | C2 | 4 | 6 | 0 |
| `hasSession` | method | public | 3187-3190 | 4 | 7 | C1 | 1 | 1 | 0 |
| `hasAnsweredSession` | method | public | 3198-3203 | 6 | 13 | C1 | 1 | 2 | 0 |
| `deleteSession` | method | public | 3211-3220 | 10 | 17 | C1 | 1 | 1 | 0 |
| `buildSession` | method | public | 3235-3253 | 19 | 33 | C1 | 0 | 0 | 0 |
| `_buildSessionSerialized` | method | private | 3255-3374 | 120 | 121 | C1 | 7 | 4 | 0 |
| `_sessionTails` | field | private | 3401-3401 | 1 | 27 | C1 | 0 | 0 | 0 |
| `_sessionLockName` | method | private | 3411-3419 | 9 | 18 | C1 | 0 | 0 | 0 |
| `_runSessionSerialized` | method | private | 3426-3439 | 14 | 20 | C1 | 0 | 0 | 0 |
| `_encryptInFlight` | field | private | 3447-3447 | 1 | 8 | C1 | 0 | 0 | 0 |
| `encrypt` | method | public | 3454-3497 | 44 | 50 | C1 | 0 | 0 | 0 |
| `_encryptSerialized` | method | private | 3499-3518 | 20 | 21 | C1 | 2 | 4 | 0 |
| `decrypt` | method | public | 3528-3563 | 36 | 45 | C1 | 0 | 0 | 0 |
| `_decryptSerialized` | method | private | 3565-3593 | 29 | 30 | C1 | 5 | 4 | 0 |
| `generateMorePreKeys` | method | public | 3610-3617 | 8 | 24 | C2 | 0 | 0 | 0 |
| `_generateMorePreKeysLocked` | method | private | 3619-3659 | 41 | 42 | C2 | 1 | 3 | 0 |
| `_highestStoredPreKeyId` | method | private | 3667-3683 | 17 | 24 | C2 | 0 | 1 | 0 |
| `getIdentityFingerprint` | method | public | 3686-3690 | 5 | 7 | C3 | 0 | 1 | 0 |
| `getPeerIdentityFingerprint` | method | public | 3707-3719 | 13 | 29 | C3 | 0 | 1 | 0 |
| `peerIdentityVerification` | method | public | 3729-3788 | 60 | 69 | C3 | 1 | 3 | 0 |
| `peerTofuIdentityBase64` | method | public | 3803-3815 | 13 | 27 | C3 | 0 | 1 | 0 |
| `stageAccountAnchor` | method | public | 3822-3832 | 11 | 17 | C3 | 1 | 1 | 0 |
| `replaceStaleAccountAnchor` | method | public | 3842-3871 | 30 | 39 | C3 | 1 | 2 | 0 |
| `peerAccountAnchorForGate` | method | public | 3892-3900 | 9 | 29 | C3 | 0 | 1 | 0 |
| `peerIdentityAt` | method | public | 3909-3919 | 11 | 19 | C3 | 1 | 1 | 0 |
| `debugSavePeerIdentity` | method | public | 3925-3930 | 6 | 11 | C3 | 2 | 1 | 0 |
| `_formatIdentityFingerprint` | method | private | 3934-3945 | 12 | 15 | C3 | 1 | 0 | 0 |
| `currentIdentityPublicKeyBase64` | method | public | 3950-3958 | 9 | 13 | C3 | 0 | 1 | 0 |
| `carriesOwnIdentity` | method | public | 3963-3966 | 4 | 8 | C3 | 0 | 0 | 0 |
| `preKeyWouldReplaceSession` | method | public | 3976-3992 | 17 | 26 | C1 | 1 | 1 | 0 |
| `preKeyFromNewIdentitySession` | method | public | 4001-4017 | 17 | 25 | C1 | 1 | 1 | 0 |
| `_loadAnchorMirror` | method | private | 4022-4031 | 10 | 14 | C3 | 0 | 1 | 0 |
| `accountAnchorSync` | method | public | 4037-4038 | 2 | 7 | C3 | 0 | 1 | 0 |
| `sessionRemoteIdentity` | method | public | 4045-4055 | 11 | 17 | C1 | 0 | 0 | 0 |
| `_remoteIdentityOf` | method | private | 4059-4070 | 12 | 15 | C1 | 1 | 1 | 0 |
| `_stampBeforeAnchorMoves` | method | private | 4075-4085 | 11 | 15 | C3 | 0 | 1 | 0 |
| `friendFrameIdentityOf` | method | public | 4091-4097 | 7 | 12 | C3 | 0 | 0 | 0 |
| `currentRegistrationId` | method | public | 4102-4109 | 8 | 12 | C3 | 0 | 1 | 0 |
| `_materialDeviceKey` | method | private | 4111-4111 | 1 | 2 | C4 | 0 | 0 | 0 |
| `_linkUnsettledKey` | method | private | 4116-4116 | 1 | 5 | C5 | 0 | 0 | 0 |
| `materialDeviceStamp` | method | public | 4122-4128 | 7 | 12 | C4 | 0 | 0 | 0 |
| `holdsNoIdentity` | method | public | 4133-4141 | 9 | 13 | C3 | 0 | 2 | 0 |
| `_readMaterialStamp` | method | private | 4145-4148 | 4 | 7 | C4 | 0 | 1 | 0 |
| `confirmMaterialDeviceId` | method | public | 4157-4176 | 20 | 28 | C4 | 0 | 1 | 0 |
| `clearMaterialDeviceStamp` | method | public | 4181-4187 | 7 | 11 | C4 | 0 | 1 | 0 |
| `_preKeyToUploadFormat` | method | private | 4189-4192 | 4 | 5 | C2 | 1 | 0 | 0 |
| `getKeyBundleForReupload` | method | public | 4196-4215 | 20 | 23 | C2 | 0 | 3 | 0 |
| `_saveRawDecryptedContent` | method | private | 4222-4256 | 35 | 41 | C6 | 0 | 0 | 1 |
| `_loadRawDecryptedContent` | method | private | 4258-4275 | 18 | 19 | C6 | 0 | 0 | 1 |
| `_metaConversationId` | field | private | 4289-4290 | 2 | 15 | C6 | 0 | 0 | 0 |
| `_metaSavedAt` | field | private | 4291-4291 | 1 | 1 | C6 | 0 | 0 | 0 |
| `_metaCreatedAt` | field | private | 4292-4292 | 1 | 1 | C6 | 0 | 0 | 0 |
| `_metaExpiresAt` | field | private | 4293-4293 | 1 | 1 | C6 | 0 | 0 | 0 |
| `_metaDisappearAfter` | field | private | 4294-4295 | 2 | 2 | C6 | 0 | 0 | 0 |
| `_metaWireId` | field | private | 4296-4296 | 1 | 1 | C6 | 0 | 0 | 0 |
| `_metaWireSender` | field | private | 4297-4297 | 1 | 1 | C6 | 0 | 0 | 0 |
| `placeholderContents` | field | public | 4308-4317 | 10 | 20 | C6 | 0 | 0 | 0 |
| `saveDecryptedContent` | method | public | 4341-4377 | 37 | 60 | C6 | 0 | 0 | 0 |
| `_decryptedSaveTails` | field | private | 4381-4381 | 1 | 4 | C6 | 0 | 0 | 0 |
| `_saveDecryptedContent` | method | private | 4383-4535 | 153 | 154 | C6 | 0 | 0 | 3 |
| `getDecryptedContent` | method | public | 4540-4558 | 19 | 23 | C6 | 0 | 0 | 3 |
| `recordExists` | method | public | 4568-4585 | 18 | 27 | C6 | 0 | 0 | 3 |
| `_legacyDecryptedContentFallback` | method | private | 4598-4601 | 4 | 16 | C6 | 0 | 1 | 0 |
| `getDecryptedContentMany` | method | public | 4629-4663 | 35 | 62 | C6 | 0 | 0 | 3 |
| `clearDecryptedContentCache` | method | public | 4679-4790 | 112 | 127 | C6 | 0 | 2 | 2 |
| `removeDecryptedContent` | method | public | 4817-4900 | 84 | 110 | C6 | 0 | 1 | 1 |
| `retentionWindow` | field | public | 4908-4908 | 1 | 8 | C6 | 0 | 0 | 0 |
| `_retentionEpochKey` | method | private | 4910-4910 | 1 | 2 | C6 | 0 | 0 | 0 |
| `messageIdsForConversations` | method | public | 4927-4938 | 12 | 28 | C6 | 0 | 0 | 0 |
| `destroyableMessageIds` | method | public | 4952-4987 | 36 | 49 | C6 | 0 | 0 | 0 |
| `storedMessageIds` | method | public | 4998-5023 | 26 | 36 | C6 | 0 | 0 | 1 |
| `wireHeldByOther` | method | public | 5035-5039 | 5 | 16 | C6 | 0 | 0 | 0 |
| `wireHolder` | method | public | 5047-5050 | 4 | 11 | C6 | 0 | 0 | 0 |
| `_cachedWireClaims` | method | private | 5055-5066 | 12 | 16 | C6 | 0 | 0 | 0 |
| `_installWireClaims` | method | private | 5068-5082 | 15 | 16 | C6 | 0 | 0 | 0 |
| `_wireClaims` | field | private | 5084-5084 | 1 | 2 | C6 | 0 | 0 | 0 |
| `_wireScan` | field | private | 5085-5085 | 1 | 1 | C6 | 0 | 0 | 0 |
| `forgetWireClaims` | method | public | 5090-5093 | 4 | 8 | C6 | 0 | 0 | 0 |
| `localMessageRecords` | method | public | 5101-5106 | 6 | 13 | C6 | 0 | 0 | 0 |
| `allLocalMessageRecords` | method | public | 5111-5129 | 19 | 23 | C6 | 0 | 0 | 2 |
| `_scanWireClaims` | method | private | 5142-5182 | 41 | 53 | C6 | 0 | 1 | 4 |
| `_boxTombstoneCap` | field | private | 5203-5203 | 1 | 21 | C7 | 0 | 0 | 0 |
| `_boxTombstoneLife` | field | private | 5204-5204 | 1 | 1 | C7 | 0 | 0 | 0 |
| `_boxTombstoneKey` | method | private | 5206-5206 | 1 | 2 | C7 | 0 | 0 | 0 |
| `_tombstoneOf` | method | private | 5208-5208 | 1 | 2 | C7 | 0 | 0 | 0 |
| `boxTombstoneOf` | method | public | 5213-5224 | 12 | 16 | C7 | 0 | 0 | 1 |
| `boxTombstoned` | method | public | 5227-5228 | 2 | 4 | C7 | 0 | 0 | 0 |
| `boxTombstoneSnapshot` | method | public | 5237-5246 | 10 | 18 | C7 | 0 | 0 | 1 |
| `addBoxTombstone` | method | public | 5251-5256 | 6 | 10 | C7 | 0 | 0 | 0 |
| `tombstoneDestroyed` | method | public | 5266-5272 | 7 | 16 | C7 | 0 | 0 | 0 |
| `_writeBoxTombstones` | method | private | 5274-5321 | 48 | 49 | C7 | 0 | 0 | 1 |
| `_peerBoxWiresOf` | method | private | 5326-5338 | 13 | 17 | C7 | 0 | 0 | 0 |
| `_readBoxTombstones` | method | private | 5340-5356 | 17 | 18 | C7 | 0 | 0 | 1 |
| `_boxSeenCap` | field | private | 5369-5369 | 1 | 13 | C7 | 0 | 0 | 0 |
| `_boxSeenKey` | method | private | 5371-5371 | 1 | 2 | C7 | 0 | 0 | 0 |
| `boxSeenMarks` | method | public | 5376-5397 | 22 | 26 | C7 | 0 | 0 | 1 |
| `markBoxChatSeen` | method | public | 5401-5416 | 16 | 19 | C7 | 0 | 0 | 1 |
| `_boxSeenTail` | field | private | 5420-5420 | 1 | 4 | C7 | 0 | 0 | 0 |
| `_boxSeenWrite` | method | private | 5422-5437 | 16 | 17 | C7 | 0 | 0 | 0 |
| `_readBoxSeen` | method | private | 5439-5460 | 22 | 23 | C7 | 0 | 0 | 1 |
| `_writeBoxSeen` | method | private | 5462-5478 | 17 | 18 | C7 | 0 | 0 | 1 |
| `_boxOwedCap` | field | private | 5490-5490 | 1 | 12 | C7 | 0 | 0 | 0 |
| `_boxOwedKey` | method | private | 5492-5492 | 1 | 2 | C7 | 0 | 0 | 0 |
| `boxOwedDelivered` | method | public | 5497-5505 | 9 | 13 | C7 | 0 | 0 | 1 |
| `_boxOwedPending` | field | private | 5511-5511 | 1 | 6 | C7 | 0 | 0 | 0 |
| `_boxOwedBatch` | field | private | 5512-5512 | 1 | 1 | C7 | 0 | 0 | 0 |
| `oweBoxDelivered` | method | public | 5516-5532 | 17 | 20 | C7 | 0 | 0 | 1 |
| `dropBoxOwedDelivered` | method | public | 5535-5550 | 16 | 18 | C7 | 0 | 0 | 1 |
| `dropBoxOwedOfPeer` | method | public | 5554-5562 | 9 | 12 | C7 | 0 | 0 | 1 |
| `_boxOwedTail` | field | private | 5566-5566 | 1 | 4 | C7 | 0 | 0 | 0 |
| `_boxOwedWrite` | method | private | 5568-5583 | 16 | 17 | C7 | 0 | 0 | 0 |
| `_readBoxOwed` | method | private | 5585-5609 | 25 | 26 | C7 | 0 | 0 | 1 |
| `_writeBoxOwed` | method | private | 5611-5631 | 21 | 22 | C7 | 0 | 0 | 1 |
| `_parkedBoxActionCap` | field | private | 5644-5644 | 1 | 13 | C7 | 0 | 0 | 0 |
| `_parkedBoxActionKey` | method | private | 5646-5646 | 1 | 2 | C7 | 0 | 0 | 0 |
| `_parkedOf` | method | private | 5648-5649 | 2 | 3 | C7 | 0 | 0 | 0 |
| `_parkedReceivedKey` | field | private | 5651-5651 | 1 | 2 | C7 | 0 | 0 | 0 |
| `parkBoxAction` | method | public | 5655-5692 | 38 | 41 | C7 | 0 | 0 | 2 |
| `parkedBoxActions` | method | public | 5696-5712 | 17 | 20 | C7 | 0 | 0 | 1 |
| `dropParkedBoxActions` | method | public | 5715-5736 | 22 | 24 | C7 | 0 | 0 | 2 |
| `_dropParkedFor` | method | private | 5741-5762 | 22 | 26 | C7 | 0 | 0 | 2 |
| `_parkedTail` | field | private | 5768-5768 | 1 | 6 | C7 | 0 | 0 | 0 |
| `_parkedWrite` | method | private | 5770-5776 | 7 | 8 | C7 | 0 | 0 | 1 |
| `_parkedAt` | method | private | 5778-5779 | 2 | 3 | C7 | 0 | 0 | 0 |
| `_readParkedBoxActions` | method | private | 5782-5812 | 31 | 33 | C7 | 0 | 0 | 1 |
| `boxUnsentCap` | field | public | 5831-5831 | 1 | 19 | C7 | 0 | 0 | 0 |
| `_boxUnsentLife` | field | private | 5833-5833 | 1 | 2 | C7 | 0 | 0 | 0 |
| `_boxUnsentPrefix` | method | private | 5835-5835 | 1 | 2 | C7 | 0 | 0 | 0 |
| `saveBoxUnsent` | method | public | 5841-5876 | 36 | 41 | C7 | 0 | 0 | 1 |
| `boxUnsent` | method | public | 5880-5902 | 23 | 26 | C7 | 0 | 0 | 1 |
| `boxUnsentWaitingKey` | field | public | 5908-5908 | 1 | 6 | C7 | 0 | 0 | 0 |
| `boxUnsentQueuedAtKey` | field | public | 5909-5909 | 1 | 1 | C7 | 0 | 0 | 0 |
| `boxUnsentWaits` | method | public | 5912-5913 | 2 | 4 | C7 | 0 | 0 | 0 |
| `boxUnsentWaiting` | method | public | 5917-5936 | 20 | 23 | C7 | 0 | 0 | 1 |
| `setBoxUnsentWaiting` | method | public | 5941-5973 | 33 | 37 | C7 | 0 | 0 | 1 |
| `dropBoxUnsent` | method | public | 5977-5988 | 12 | 15 | C7 | 0 | 0 | 1 |
| `clearBoxUnsent` | method | public | 5992-6005 | 14 | 17 | C7 | 0 | 0 | 1 |
| `_boxUnsentTail` | field | private | 6007-6007 | 1 | 2 | C7 | 0 | 0 | 0 |
| `_boxUnsentWrite` | method | private | 6009-6015 | 7 | 8 | C7 | 0 | 0 | 0 |
| `_boxUnsentAt` | method | private | 6017-6017 | 1 | 2 | C7 | 0 | 0 | 0 |
| `_readBoxUnsent` | method | private | 6023-6055 | 33 | 38 | C7 | 0 | 0 | 1 |
| `_retiredCap` | field | private | 6071-6071 | 1 | 16 | C6 | 0 | 0 | 0 |
| `_retiredKey` | method | private | 6073-6073 | 1 | 2 | C6 | 0 | 0 | 0 |
| `retiredMessageIds` | method | public | 6075-6085 | 11 | 12 | C6 | 0 | 0 | 1 |
| `markRetired` | method | public | 6089-6111 | 23 | 26 | C6 | 0 | 0 | 1 |
| `_readRetired` | method | private | 6113-6123 | 11 | 12 | C6 | 0 | 0 | 1 |
| `_ledgerCap` | field | private | 6148-6148 | 1 | 25 | C6 | 0 | 0 | 0 |
| `_ledgerKey` | method | private | 6156-6156 | 1 | 8 | C6 | 0 | 0 | 0 |
| `_pendingLedgerIds` | field | private | 6161-6161 | 1 | 5 | C6 | 0 | 0 | 0 |
| `_ledgerFlushThreshold` | field | private | 6165-6165 | 1 | 4 | C6 | 0 | 0 | 0 |
| `_noteDecrypted` | method | private | 6167-6177 | 11 | 12 | C6 | 0 | 0 | 0 |
| `flushDecryptedLedger` | method | public | 6182-6203 | 22 | 26 | C6 | 0 | 0 | 1 |
| `backfillLedgerFromStore` | method | public | 6224-6266 | 43 | 63 | C6 | 0 | 0 | 2 |
| `decryptedLedgerIds` | method | public | 6268-6278 | 11 | 12 | C6 | 0 | 0 | 1 |
| `forgetDecryptedMany` | method | public | 6290-6307 | 18 | 29 | C6 | 0 | 0 | 1 |
| `_readLedgerAuthoritative` | method | private | 6311-6325 | 15 | 18 | C6 | 0 | 0 | 3 |
| `rawReplayExists` | method | public | 6334-6348 | 15 | 23 | C6 | 0 | 0 | 3 |
| `_readLedger` | method | private | 6350-6360 | 11 | 12 | C6 | 0 | 0 | 1 |
| `_recordExpiryDeadlineMs` | method | private | 6379-6383 | 5 | 23 | C6 | 0 | 0 | 0 |
| `_retentionEpoch` | method | private | 6391-6402 | 12 | 19 | C6 | 0 | 0 | 1 |
| `_messageIdsMatching` | method | private | 6418-6503 | 86 | 101 | C6 | 0 | 0 | 5 |
| `removePendingSendRecord` | method | public | 6515-6530 | 16 | 27 | C6 | 0 | 0 | 1 |
| `_purgeBacklogCap` | field | private | 6543-6543 | 1 | 13 | C6 | 0 | 0 | 0 |
| `_purgeBacklogKey` | method | private | 6545-6545 | 1 | 2 | C6 | 0 | 0 | 0 |
| `_purgeBacklogLockName` | method | private | 6547-6548 | 2 | 3 | C6 | 0 | 0 | 0 |
| `enqueuePurge` | method | public | 6565-6623 | 59 | 75 | C6 | 0 | 0 | 1 |
| `purgeBacklog` | method | public | 6626-6640 | 15 | 17 | C6 | 0 | 0 | 1 |
| `_purgeAmnestyKey` | method | private | 6642-6642 | 1 | 2 | C6 | 0 | 0 | 0 |
| `amnestyUnstampedPurgeObligations` | method | public | 6657-6709 | 53 | 67 | C6 | 0 | 0 | 3 |
| `resolvePurged` | method | public | 6714-6743 | 30 | 34 | C6 | 0 | 0 | 1 |
| `_readPurgeBacklog` | method | private | 6745-6763 | 19 | 20 | C6 | 0 | 0 | 1 |
| `_pendingSendTtl` | field | private | 6774-6774 | 1 | 11 | C6 | 0 | 0 | 0 |
| `_pendingSendPrefix` | method | private | 6776-6776 | 1 | 2 | C6 | 0 | 0 | 0 |
| `_pendingSendRecordKey` | method | private | 6778-6779 | 2 | 3 | C6 | 0 | 0 | 0 |
| `prunePendingSendRecords` | method | public | 6784-6804 | 21 | 25 | C6 | 0 | 0 | 1 |
| `clearAllKeys` | method | public | 6825-6902 | 78 | 98 | C9 | 0 | 3 | 2 |
| `revokeForPasscodeLock` | method | public | 6925-6941 | 17 | 39 | C8 | 0 | 2 | 2 |
| `_decryptedContentPrefix` | method | private | 6943-6943 | 1 | 2 | C6 | 0 | 0 | 0 |
| `_decryptedContentKey` | method | private | 6945-6946 | 2 | 3 | C6 | 0 | 0 | 0 |
| `_rawDecryptedContentPrefix` | method | private | 6948-6949 | 2 | 3 | C6 | 0 | 0 | 0 |
| `_rawDecryptedContentCacheLimit` | field | private | 6950-6950 | 1 | 1 | C6 | 0 | 0 | 0 |
| `_rawDecryptedContentKey` | method | private | 6952-6953 | 2 | 3 | C6 | 0 | 0 | 0 |
| `removeRawReplay` | method | public | 6958-6965 | 8 | 12 | C6 | 0 | 0 | 1 |
| `_pruneRawDecryptedContent` | method | private | 6972-6989 | 18 | 24 | C6 | 0 | 0 | 1 |
| `_cachedContentEstimate` | field | private | 7003-7003 | 1 | 14 | C6 | 0 | 0 | 0 |
| `_pruneDecryptedContentCache` | method | private | 7005-7083 | 79 | 80 | C6 | 0 | 1 | 3 |
| `_cachedContentKeys` | method | private | 7088-7109 | 22 | 26 | C6 | 0 | 1 | 2 |

### Inventory: `EncryptionProvider` (`frontend/lib/providers/encryption_provider.dart:65-4656`, 322 members)

`lines` = the member's own LSP range. `ext` = `lines` plus the doc comments and blank lines between the previous member's end and this member's start (what the concern tables sum). `lib` = count of vendored-library type names in the body (comments stripped); `sig` = references to the four Signal stores or `_storage`; `kv` = references to the content-store handle.

| member | kind | vis | range | lines | ext | concern | lib | sig | kv |
|---|---|---|---|---|---|---|---|---|---|
| `EncryptionProvider` | ctor | public | 66-108 | 43 | 43 | C9 | 0 | 0 | 0 |
| `_revoker` | field | private | 110-110 | 1 | 2 | C8 | 0 | 0 | 0 |
| `_backupCodec` | field | private | 115-115 | 1 | 5 | C5 | 0 | 0 | 0 |
| `_dakStore` | field | private | 118-118 | 1 | 3 | C5 | 0 | 0 | 0 |
| `_clock` | field | private | 122-122 | 1 | 4 | C4 | 0 | 0 | 0 |
| `_e2eFlowLog` | method | private | 124-127 | 4 | 5 | C10a | 0 | 0 | 0 |
| `_encryptionService` | field | private | 130-130 | 1 | 3 | C10a | 0 | 0 | 0 |
| `encryptionService` | property | public | 135-135 | 1 | 5 | C5 | 0 | 0 | 0 |
| `_e2eInitialized` | field | private | 136-136 | 1 | 1 | C9 | 0 | 0 | 0 |
| `_pendingPreKeyFetches` | field | private | 137-138 | 2 | 2 | C2 | 0 | 0 | 0 |
| `_sessionBuilds` | field | private | 146-146 | 1 | 8 | C1 | 0 | 0 | 0 |
| `_pendingIdentityProbes` | field | private | 156-156 | 1 | 10 | C3 | 0 | 0 | 0 |
| `_generatingMoreKeys` | field | private | 157-157 | 1 | 1 | C2 | 0 | 0 | 0 |
| `_forceSessionRebuild` | field | private | 161-161 | 1 | 4 | C1 | 0 | 0 | 0 |
| `_decryptedContentCache` | field | private | 165-165 | 1 | 4 | C6 | 0 | 0 | 0 |
| `_emit` | field | private | 168-168 | 1 | 3 | C10a | 0 | 0 | 0 |
| `_currentUserId` | field | private | 170-170 | 1 | 2 | C9 | 0 | 0 | 0 |
| `onE2EReady` | field | public | 173-173 | 1 | 3 | C9 | 0 | 0 | 0 |
| `onDeviceListInvalidated` | field | public | 180-180 | 1 | 7 | C4 | 0 | 0 | 0 |
| `onBoxMediaDestroyed` | field | public | 187-187 | 1 | 7 | C6 | 0 | 0 | 0 |
| `isE2EReady` | property | public | 192-192 | 1 | 5 | C9 | 0 | 0 | 0 |
| `isGeneratingMoreKeys` | property | public | 195-195 | 1 | 3 | C2 | 0 | 0 | 0 |
| `hadIdentityReset` | property | public | 199-199 | 1 | 4 | C3 | 0 | 0 | 0 |
| `takeIdentityMinted` | method | public | 204-208 | 5 | 9 | C3 | 0 | 0 | 0 |
| `identityIncomplete` | property | public | 217-217 | 1 | 9 | C3 | 0 | 0 | 0 |
| `_identityIncomplete` | field | private | 218-218 | 1 | 1 | C3 | 0 | 0 | 0 |
| `keepKeysPending` | property | public | 227-227 | 1 | 9 | C5 | 0 | 0 | 0 |
| `_keepKeysPending` | field | private | 228-228 | 1 | 1 | C5 | 0 | 0 | 0 |
| `_mintWithoutWords` | field | private | 231-231 | 1 | 3 | C5 | 0 | 0 | 0 |
| `keepKeysBusy` | property | public | 234-234 | 1 | 3 | C5 | 0 | 0 | 0 |
| `_keepKeysBusy` | field | private | 235-235 | 1 | 1 | C5 | 0 | 0 | 0 |
| `owedEnrolment` | property | public | 241-241 | 1 | 6 | C5 | 0 | 0 | 0 |
| `_owedEnrolment` | field | private | 242-242 | 1 | 1 | C5 | 0 | 0 | 0 |
| `identityCheckUnavailable` | property | public | 250-250 | 1 | 8 | C3 | 0 | 0 | 0 |
| `_identityCheckUnavailable` | field | private | 251-251 | 1 | 1 | C3 | 0 | 0 | 0 |
| `_setIdentityCheckUnavailable` | method | private | 252-256 | 5 | 5 | C3 | 0 | 0 | 0 |
| `retryE2EInit` | method | public | 261-265 | 5 | 9 | C9 | 0 | 0 | 0 |
| `peersWithChangedIdentity` | property | public | 270-271 | 2 | 6 | C3 | 0 | 0 | 0 |
| `peersRefusedIdentity` | property | public | 278-278 | 1 | 7 | C3 | 0 | 0 | 0 |
| `peersWithHeldMessages` | property | public | 282-282 | 1 | 4 | C3 | 0 | 0 | 0 |
| `onHeldFramesReleased` | field | public | 287-287 | 1 | 5 | C3 | 0 | 0 | 0 |
| `onAnchorMoved` | field | public | 292-292 | 1 | 5 | C3 | 0 | 0 | 0 |
| `drainReleasedFrames` | method | public | 296-297 | 2 | 5 | C3 | 0 | 0 | 0 |
| `holdForeignFrame` | method | public | 300-301 | 2 | 4 | C3 | 0 | 0 | 0 |
| `peersCalmHeld` | property | public | 305-305 | 1 | 4 | C3 | 0 | 0 | 0 |
| `calmHoldEligible` | method | public | 308-309 | 2 | 4 | C3 | 0 | 0 | 0 |
| `holdCalm` | method | public | 312-315 | 4 | 6 | C3 | 0 | 0 | 0 |
| `releaseCalm` | method | public | 319-322 | 4 | 7 | C3 | 0 | 0 | 0 |
| `_calmConfirming` | field | private | 326-326 | 1 | 4 | C3 | 0 | 0 | 0 |
| `confirmCalmKey` | method | public | 337-407 | 71 | 81 | C3 | 0 | 0 | 0 |
| `isPeerVerified` | method | public | 410-411 | 2 | 4 | C3 | 0 | 0 | 0 |
| `markPeerVerified` | method | public | 414-424 | 11 | 13 | C3 | 0 | 0 | 0 |
| `peerKeyChangeLog` | method | public | 428-429 | 2 | 5 | C3 | 0 | 0 | 0 |
| `forgetKeyChangeLog` | method | public | 433-434 | 2 | 5 | C3 | 0 | 0 | 0 |
| `peerKeyChangeNotes` | property | public | 439-440 | 2 | 6 | C3 | 0 | 0 | 0 |
| `dismissPeerKeyChangeNote` | method | public | 445-451 | 7 | 11 | C3 | 0 | 0 | 0 |
| `keyChangeWarnings` | property | public | 456-458 | 3 | 7 | C3 | 0 | 0 | 0 |
| `ownIdentityReplacedAt` | property | public | 463-463 | 1 | 5 | C3 | 0 | 0 | 0 |
| `pendingPreKeyFetches` | property | public | 466-467 | 2 | 4 | C2 | 0 | 0 | 0 |
| `setEmitCallback` | method | public | 473-475 | 3 | 8 | C10a | 0 | 0 | 0 |
| `encrypt` | method | public | 481-498 | 18 | 23 | C1 | 0 | 0 | 0 |
| `decrypt` | method | public | 508-527 | 20 | 29 | C1 | 0 | 0 | 0 |
| `carriesOwnIdentity` | method | public | 532-533 | 2 | 6 | C3 | 0 | 0 | 0 |
| `preKeyWouldReplaceSession` | method | public | 539-547 | 9 | 14 | C1 | 0 | 0 | 0 |
| `preKeyFromNewIdentity` | method | public | 554-562 | 9 | 15 | C1 | 0 | 0 | 0 |
| `friendFrameIdentity` | method | public | 567-570 | 4 | 8 | C3 | 0 | 0 | 0 |
| `sessionRemoteIdentity` | method | public | 575-576 | 2 | 6 | C1 | 0 | 0 | 0 |
| `accountAnchorSync` | method | public | 580-581 | 2 | 5 | C3 | 0 | 0 | 0 |
| `wireAnchorTags` | method | public | 585-593 | 9 | 12 | C3 | 0 | 0 | 0 |
| `ensureSession` | method | public | 599-693 | 95 | 100 | C1 | 0 | 0 | 0 |
| `_buildServedSession` | method | private | 697-718 | 22 | 25 | C1 | 0 | 0 | 0 |
| `_fetchAndBuildSession` | method | private | 722-778 | 57 | 60 | C1 | 0 | 0 | 0 |
| `buildSessionFromServedBundle` | method | public | 787-808 | 22 | 30 | C1 | 0 | 0 | 0 |
| `_accountIdentityAnchor` | method | private | 836-880 | 45 | 72 | C3 | 0 | 0 | 0 |
| `needsSessionRebuild` | method | public | 883-885 | 3 | 5 | C1 | 0 | 0 | 0 |
| `clearSessionRebuild` | method | public | 888-890 | 3 | 5 | C1 | 0 | 0 | 0 |
| `markSessionRebuild` | method | public | 894-896 | 3 | 6 | C1 | 0 | 0 | 0 |
| `_deviceListCache` | field | private | 901-901 | 1 | 5 | C4 | 0 | 0 | 0 |
| `_pendingDeviceListFetches` | field | private | 907-908 | 2 | 7 | C4 | 0 | 0 | 0 |
| `_ownDeviceId` | field | private | 913-913 | 1 | 5 | C4 | 0 | 0 | 0 |
| `ownDeviceId` | property | public | 915-915 | 1 | 2 | C4 | 0 | 0 | 0 |
| `_ownDeviceIdConfirmed` | field | private | 926-926 | 1 | 11 | C4 | 0 | 0 | 0 |
| `ownDeviceIdConfirmed` | property | public | 928-928 | 1 | 2 | C4 | 0 | 0 | 0 |
| `setOwnDeviceId` | method | public | 934-943 | 10 | 15 | C4 | 0 | 0 | 0 |
| `deviceMaterialMismatch` | property | public | 949-949 | 1 | 6 | C4 | 0 | 0 | 0 |
| `_deviceMaterialMismatch` | field | private | 950-950 | 1 | 1 | C4 | 0 | 0 | 0 |
| `_verifyMaterialDeviceStamp` | method | private | 952-963 | 12 | 13 | C4 | 0 | 0 | 0 |
| `storedSessionDeviceId` | field | public | 968-969 | 2 | 6 | C4 | 0 | 0 | 0 |
| `_previousDeviceLifeIds` | method | private | 977-985 | 9 | 16 | C4 | 0 | 0 | 0 |
| `previousDeviceLife` | property | public | 996-996 | 1 | 11 | C4 | 0 | 0 | 0 |
| `previousLifeCheckedFor` | property | public | 1000-1000 | 1 | 4 | C4 | 0 | 0 | 0 |
| `_previousLife` | field | private | 1003-1003 | 1 | 3 | C4 | 0 | 0 | 0 |
| `_previousLifeCheck` | field | private | 1004-1004 | 1 | 1 | C4 | 0 | 0 | 0 |
| `awaitingIdentityVerdict` | property | public | 1014-1018 | 5 | 14 | C4 | 0 | 0 | 0 |
| `_identityVerdictIn` | property | private | 1019-1020 | 2 | 2 | C4 | 0 | 0 | 0 |
| `kIdentityVerdictWait` | field | public | 1021-1021 | 1 | 1 | C4 | 0 | 0 | 0 |
| `_keylessBootFor` | field | private | 1022-1022 | 1 | 1 | C4 | 0 | 0 | 0 |
| `_identityVerdictWaitSpent` | field | private | 1023-1023 | 1 | 1 | C4 | 0 | 0 | 0 |
| `_identityVerdictTimer` | field | private | 1024-1024 | 1 | 1 | C4 | 0 | 0 | 0 |
| `checkPreviousDeviceLife` | method | public | 1029-1044 | 16 | 20 | C4 | 0 | 0 | 0 |
| `_awaitIdentityVerdict` | method | private | 1046-1055 | 10 | 11 | C4 | 0 | 0 | 0 |
| `notifyListeners` | method | public | 1060-1067 | 8 | 12 | C9 | 0 | 0 | 0 |
| `_notePreviousDeviceLife` | method | private | 1069-1086 | 18 | 19 | C4 | 0 | 0 | 0 |
| `onPreviousDeviceLife` | field | public | 1091-1091 | 1 | 5 | C4 | 0 | 0 | 0 |
| `stillPreviousDeviceLife` | method | public | 1095-1096 | 2 | 5 | C4 | 0 | 0 | 0 |
| `stampedDeviceRevoked` | method | public | 1106-1122 | 17 | 26 | C4 | 0 | 0 | 0 |
| `forgetPreviousDeviceLife` | method | public | 1125-1130 | 6 | 8 | C4 | 0 | 0 | 0 |
| `onFreshDeviceLife` | field | public | 1137-1137 | 1 | 7 | C5 | 0 | 0 | 0 |
| `prepareFreshDeviceLife` | method | public | 1146-1160 | 15 | 23 | C5 | 0 | 0 | 0 |
| `linkGateway` | method | public | 1164-1167 | 4 | 7 | C5 | 0 | 0 | 0 |
| `cachedDeviceList` | method | public | 1170-1171 | 2 | 4 | C4 | 0 | 0 | 0 |
| `invalidateDeviceList` | method | public | 1187-1194 | 8 | 23 | C4 | 0 | 0 | 0 |
| `getVerifiedDeviceList` | method | public | 1206-1220 | 15 | 26 | C4 | 0 | 0 | 0 |
| `_carriedLookupSpent` | field | private | 1224-1224 | 1 | 4 | C4 | 0 | 0 | 0 |
| `_relookupOwed` | field | private | 1231-1231 | 1 | 7 | C4 | 0 | 0 | 0 |
| `_relookupAt` | field | private | 1235-1235 | 1 | 4 | C4 | 0 | 0 | 0 |
| `_relookups` | field | private | 1236-1236 | 1 | 1 | C4 | 0 | 0 | 0 |
| `_lookupFailures` | field | private | 1240-1240 | 1 | 4 | C4 | 0 | 0 | 0 |
| `_servedIdentity` | field | private | 1245-1245 | 1 | 5 | C4 | 0 | 0 | 0 |
| `_relookupAvailable` | method | private | 1253-1258 | 6 | 13 | C4 | 0 | 0 | 0 |
| `_owedRelookup` | method | private | 1264-1269 | 6 | 11 | C4 | 0 | 0 | 0 |
| `_takeLookup` | method | private | 1279-1303 | 25 | 34 | C4 | 0 | 0 | 0 |
| `_lookupUnanswered` | method | private | 1309-1317 | 9 | 14 | C4 | 0 | 0 | 0 |
| `_forgetFriendLookups` | method | private | 1321-1329 | 9 | 12 | C4 | 0 | 0 | 0 |
| `keepsDeviceListFor` | field | public | 1334-1334 | 1 | 5 | C4 | 0 | 0 | 0 |
| `isBoxOnlyPeer` | field | public | 1341-1341 | 1 | 7 | C4 | 0 | 0 | 0 |
| `listsByHandle` | field | public | 1349-1349 | 1 | 8 | C4 | 0 | 0 | 0 |
| `listIsByHandle` | method | public | 1353-1355 | 3 | 6 | C4 | 0 | 0 | 0 |
| `servedBundleFor` | field | public | 1359-1359 | 1 | 4 | C4 | 0 | 0 | 0 |
| `lookupBoxPeerList` | field | public | 1365-1365 | 1 | 6 | C4 | 0 | 0 | 0 |
| `_boxListLookups` | field | private | 1367-1367 | 1 | 2 | C4 | 0 | 0 | 0 |
| `adoptServedAccount` | method | public | 1387-1450 | 64 | 83 | C4 | 0 | 0 | 0 |
| `_listPassesAdoptChecks` | method | private | 1455-1468 | 14 | 18 | C4 | 0 | 0 | 0 |
| `_boxGapSince` | field | private | 1475-1475 | 1 | 7 | C4 | 0 | 0 | 0 |
| `_serverVerifiedAt` | field | private | 1478-1478 | 1 | 3 | C4 | 0 | 0 | 0 |
| `_boxListsStampedAt` | field | private | 1480-1480 | 1 | 2 | C4 | 0 | 0 | 0 |
| `_noteBoxGap` | method | private | 1482-1491 | 10 | 11 | C4 | 0 | 0 | 0 |
| `peerListOwedByServer` | method | public | 1497-1503 | 7 | 12 | C4 | 0 | 0 | 0 |
| `markBoxListsReady` | method | public | 1509-1523 | 15 | 20 | C4 | 0 | 0 | 0 |
| `announcedOwnList` | property | public | 1526-1527 | 2 | 4 | C4 | 0 | 0 | 0 |
| `recordAnnouncedOwnList` | method | public | 1529-1530 | 2 | 3 | C4 | 0 | 0 | 0 |
| `adoptCarriedDeviceList` | method | public | 1544-1598 | 55 | 68 | C4 | 0 | 0 | 0 |
| `_adoptDeviceListAnswer` | method | private | 1600-1685 | 86 | 87 | C4 | 0 | 0 | 0 |
| `_fetchDeviceListAnswer` | method | private | 1697-1757 | 61 | 72 | C4 | 0 | 0 | 0 |
| `_boxListLookupSpent` | field | private | 1762-1762 | 1 | 5 | C4 | 0 | 0 | 0 |
| `onDeviceList` | method | public | 1767-1777 | 11 | 15 | C4 | 0 | 0 | 0 |
| `onDeviceListChanged` | method | public | 1782-1786 | 5 | 9 | C4 | 0 | 0 | 0 |
| `hasSessionWith` | method | public | 1790-1793 | 4 | 7 | C1 | 0 | 0 | 0 |
| `friendAnsweredSession` | method | public | 1798-1807 | 10 | 14 | C1 | 0 | 0 | 0 |
| `getCachedDecryption` | method | public | 1810-1812 | 3 | 5 | C6 | 0 | 0 | 0 |
| `cacheDecryption` | method | public | 1815-1817 | 3 | 5 | C6 | 0 | 0 | 0 |
| `saveDecryptedContent` | method | public | 1822-1840 | 19 | 23 | C6 | 0 | 0 | 0 |
| `loadDecryptedLedger` | method | public | 1844-1845 | 2 | 5 | C6 | 0 | 0 | 0 |
| `flushDecryptedLedger` | method | public | 1848-1849 | 2 | 4 | C6 | 0 | 0 | 0 |
| `diagStorageSets` | method | public | 1855-1862 | 8 | 13 | C6 | 0 | 0 | 0 |
| `purgeConversations` | method | public | 1866-1880 | 15 | 18 | C6 | 0 | 0 | 0 |
| `_lastSweepFoundNothing` | field | private | 1889-1889 | 1 | 9 | C6 | 0 | 0 | 0 |
| `_sweepDiagIdCap` | field | private | 1895-1895 | 1 | 6 | C6 | 0 | 0 | 0 |
| `sweepDestroyablePlaintext` | method | public | 1909-1950 | 42 | 55 | C6 | 0 | 0 | 0 |
| `getDecryptedContent` | method | public | 1954-1956 | 3 | 6 | C6 | 0 | 0 | 0 |
| `recordExists` | method | public | 1961-1962 | 2 | 6 | C6 | 0 | 0 | 0 |
| `rawReplayExists` | method | public | 1967-1968 | 2 | 6 | C6 | 0 | 0 | 0 |
| `wireHeldByOther` | method | public | 1971-1972 | 2 | 4 | C6 | 0 | 0 | 0 |
| `wireHolder` | method | public | 1975-1975 | 1 | 3 | C6 | 0 | 0 | 0 |
| `boxTombstoned` | method | public | 1978-1979 | 2 | 4 | C7 | 0 | 0 | 0 |
| `boxTombstoneOf` | method | public | 1982-1983 | 2 | 4 | C7 | 0 | 0 | 0 |
| `addBoxTombstone` | method | public | 1986-1987 | 2 | 4 | C7 | 0 | 0 | 0 |
| `boxTombstoneSnapshot` | method | public | 1990-1991 | 2 | 4 | C7 | 0 | 0 | 0 |
| `boxSeenMarks` | method | public | 1994-1994 | 1 | 3 | C7 | 0 | 0 | 0 |
| `markBoxChatSeen` | method | public | 1997-1998 | 2 | 4 | C7 | 0 | 0 | 0 |
| `boxOwedDelivered` | method | public | 2001-2002 | 2 | 4 | C7 | 0 | 0 | 0 |
| `oweBoxDelivered` | method | public | 2005-2006 | 2 | 4 | C7 | 0 | 0 | 0 |
| `dropBoxOwedDelivered` | method | public | 2009-2013 | 5 | 7 | C7 | 0 | 0 | 0 |
| `dropBoxOwedOfPeer` | method | public | 2016-2017 | 2 | 4 | C7 | 0 | 0 | 0 |
| `parkBoxAction` | method | public | 2020-2030 | 11 | 13 | C7 | 0 | 0 | 0 |
| `parkedBoxActions` | method | public | 2033-2036 | 4 | 6 | C7 | 0 | 0 | 0 |
| `dropParkedBoxActions` | method | public | 2039-2040 | 2 | 4 | C7 | 0 | 0 | 0 |
| `saveBoxUnsent` | method | public | 2043-2047 | 5 | 7 | C7 | 0 | 0 | 0 |
| `boxUnsent` | method | public | 2050-2053 | 4 | 6 | C7 | 0 | 0 | 0 |
| `dropBoxUnsent` | method | public | 2056-2057 | 2 | 4 | C7 | 0 | 0 | 0 |
| `boxUnsentWaiting` | method | public | 2060-2061 | 2 | 4 | C7 | 0 | 0 | 0 |
| `setBoxUnsentWaiting` | method | public | 2064-2074 | 11 | 13 | C7 | 0 | 0 | 0 |
| `clearBoxUnsent` | method | public | 2077-2078 | 2 | 4 | C7 | 0 | 0 | 0 |
| `localMessageRecords` | method | public | 2081-2083 | 3 | 5 | C6 | 0 | 0 | 0 |
| `allLocalMessageRecords` | method | public | 2086-2087 | 2 | 4 | C6 | 0 | 0 | 0 |
| `removeRawReplay` | method | public | 2090-2091 | 2 | 4 | C6 | 0 | 0 | 0 |
| `clearLocalDecryptedContentCache` | method | public | 2100-2115 | 16 | 24 | C6 | 0 | 0 | 0 |
| `purgeLocalPlaintext` | method | public | 2122-2155 | 34 | 40 | C6 | 0 | 0 | 0 |
| `drainPurgeBacklog` | method | public | 2162-2191 | 30 | 36 | C6 | 0 | 0 | 0 |
| `_accountMoved` | method | private | 2195-2196 | 2 | 5 | C6 | 0 | 0 | 0 |
| `_runPurge` | method | private | 2201-2287 | 87 | 91 | C6 | 0 | 0 | 0 |
| `clearPendingPreKeyFetch` | method | public | 2294-2302 | 9 | 15 | C2 | 0 | 0 | 0 |
| `_bootMarkersProbed` | field | private | 2307-2307 | 1 | 5 | C10a | 0 | 0 | 0 |
| `_recordBootMarkersOnce` | method | private | 2315-2374 | 60 | 67 | C10a | 0 | 0 | 0 |
| `initializeE2E` | method | public | 2388-2412 | 25 | 38 | C9 | 0 | 0 | 0 |
| `_e2eInitInFlight` | field | private | 2414-2414 | 1 | 2 | C9 | 0 | 0 | 0 |
| `_initEpoch` | field | private | 2417-2417 | 1 | 3 | C9 | 0 | 0 | 0 |
| `_e2eInitInFlightEpoch` | field | private | 2418-2418 | 1 | 1 | C9 | 0 | 0 | 0 |
| `_initializeE2EInner` | method | private | 2424-2659 | 236 | 241 | C9 | 0 | 0 | 0 |
| `onKeyBundleUploaded` | method | public | 2678-2746 | 69 | 87 | C2 | 0 | 0 | 0 |
| `_pendingOneTimePreKeyUpload` | field | private | 2755-2755 | 1 | 9 | C2 | 0 | 0 | 0 |
| `_stashOneTimePreKeyUpload` | method | private | 2757-2769 | 13 | 14 | C2 | 0 | 0 | 0 |
| `_flushStashedOneTimePreKeyUpload` | method | private | 2774-2789 | 16 | 20 | C2 | 0 | 0 | 0 |
| `_dropStashedOneTimePreKeyUpload` | method | private | 2791-2796 | 6 | 7 | C2 | 0 | 0 | 0 |
| `stashOneTimePreKeysForTest` | method | public | 2803-2806 | 4 | 10 | C2 | 0 | 0 | 0 |
| `_restoreStage` | field | private | 2810-2810 | 1 | 4 | C5 | 0 | 0 | 0 |
| `_restoreFailure` | field | private | 2811-2811 | 1 | 1 | C5 | 0 | 0 | 0 |
| `_restoreAdopted` | field | private | 2817-2817 | 1 | 6 | C5 | 0 | 0 | 0 |
| `restoreStage` | property | public | 2822-2822 | 1 | 5 | C5 | 0 | 0 | 0 |
| `restoreFailure` | property | public | 2825-2825 | 1 | 3 | C5 | 0 | 0 | 0 |
| `sessionRebuildPeers` | field | public | 2830-2830 | 1 | 5 | C1 | 0 | 0 | 0 |
| `_pendingIdentityBackupAnswer` | field | private | 2832-2832 | 1 | 2 | C5 | 0 | 0 | 0 |
| `_pendingLockNonce` | field | private | 2833-2833 | 1 | 1 | C5 | 0 | 0 | 0 |
| `_pendingRestoreUploadAck` | field | private | 2834-2834 | 1 | 1 | C5 | 0 | 0 | 0 |
| `_pendingDeviceListUpdateAck` | field | private | 2835-2835 | 1 | 1 | C5 | 0 | 0 | 0 |
| `_setRestoreStage` | method | private | 2837-2841 | 5 | 6 | C5 | 0 | 0 | 0 |
| `_failRestore` | method | private | 2843-2851 | 9 | 10 | C5 | 0 | 0 | 0 |
| `_resetRestoreMachine` | method | private | 2856-2860 | 5 | 9 | C5 | 0 | 0 | 0 |
| `restoreFromPhrase` | method | public | 2869-3034 | 166 | 174 | C5 | 0 | 0 | 0 |
| `requestIdentityBackup` | method | public | 3039-3054 | 16 | 20 | C5 | 0 | 0 | 0 |
| `onIdentityBackup` | method | public | 3057-3063 | 7 | 9 | C5 | 0 | 0 | 0 |
| `_requestLockNonce` | method | private | 3066-3079 | 14 | 16 | C5 | 0 | 0 | 0 |
| `onRegistrationLockNonce` | method | public | 3082-3087 | 6 | 8 | C5 | 0 | 0 | 0 |
| `_restoreObserveUploadAck` | method | private | 3092-3106 | 15 | 19 | C5 | 0 | 0 | 0 |
| `_publishRestoredDeviceList` | method | private | 3113-3190 | 78 | 84 | C5 | 0 | 0 | 0 |
| `onDeviceListUpdated` | method | public | 3197-3203 | 7 | 13 | C5 | 0 | 0 | 0 |
| `_requestSessionRebuilds` | method | private | 3208-3220 | 13 | 17 | C1 | 0 | 0 | 0 |
| `_publishKeyBundle` | method | private | 3225-3240 | 16 | 20 | C2 | 0 | 0 | 0 |
| `_identityUploadLocked` | field | private | 3244-3244 | 1 | 4 | C3 | 0 | 0 | 0 |
| `identityUploadLocked` | property | public | 3245-3245 | 1 | 1 | C3 | 0 | 0 | 0 |
| `linkDisposesStaleMaterial` | property | public | 3254-3255 | 2 | 10 | C5 | 0 | 0 | 0 |
| `restoreMayStartFresh` | property | public | 3263-3263 | 1 | 8 | C5 | 0 | 0 | 0 |
| `restoreUnfinished` | property | public | 3282-3282 | 1 | 19 | C5 | 0 | 0 | 0 |
| `needsDeviceLink` | property | public | 3288-3289 | 2 | 7 | C5 | 0 | 0 | 0 |
| `_identityResetDeadline` | field | private | 3293-3293 | 1 | 4 | C5 | 0 | 0 | 0 |
| `_identityResetShortened` | field | private | 3294-3294 | 1 | 1 | C5 | 0 | 0 | 0 |
| `_identityResetRequestStatus` | field | private | 3295-3295 | 1 | 1 | C5 | 0 | 0 | 0 |
| `identityResetDeadline` | property | public | 3300-3300 | 1 | 5 | C5 | 0 | 0 | 0 |
| `identityResetShortened` | property | public | 3303-3303 | 1 | 3 | C5 | 0 | 0 | 0 |
| `identityResetRequestStatus` | property | public | 3309-3309 | 1 | 6 | C5 | 0 | 0 | 0 |
| `_identityResetCompleted` | field | private | 3312-3312 | 1 | 3 | C5 | 0 | 0 | 0 |
| `identityResetCompleted` | property | public | 3313-3313 | 1 | 1 | C5 | 0 | 0 | 0 |
| `clearIdentityResetRequestStatus` | method | public | 3315-3319 | 5 | 6 | C5 | 0 | 0 | 0 |
| `_identityResetAnswerTimeout` | field | private | 3325-3325 | 1 | 6 | C5 | 0 | 0 | 0 |
| `_identityResetAnswerWindow` | field | private | 3326-3326 | 1 | 1 | C5 | 0 | 0 | 0 |
| `_identityResetRefreshTimer` | field | private | 3344-3344 | 1 | 18 | C5 | 0 | 0 | 0 |
| `_identityResetRefreshPeriod` | field | private | 3345-3345 | 1 | 1 | C5 | 0 | 0 | 0 |
| `_syncIdentityResetRefresh` | method | private | 3349-3359 | 11 | 14 | C5 | 0 | 0 | 0 |
| `identityResetNoAnswerStatus` | field | public | 3363-3363 | 1 | 4 | C5 | 0 | 0 | 0 |
| `identityResetPhraseTooNewStatus` | field | public | 3372-3372 | 1 | 9 | C5 | 0 | 0 | 0 |
| `requestIdentityReset` | method | public | 3380-3397 | 18 | 25 | C5 | 0 | 0 | 0 |
| `refreshOwnAccountStatus` | method | public | 3408-3410 | 3 | 13 | C5 | 0 | 0 | 0 |
| `cancelIdentityReset` | method | public | 3414-3417 | 4 | 7 | C5 | 0 | 0 | 0 |
| `setRecoveryKey` | method | public | 3423-3442 | 20 | 25 | C5 | 0 | 0 | 0 |
| `_pendingRecoveryPhrase` | field | private | 3446-3446 | 1 | 4 | C5 | 0 | 0 | 0 |
| `_pendingRecoveryPhraseTimer` | field | private | 3447-3447 | 1 | 1 | C5 | 0 | 0 | 0 |
| `_pendingRecoveryPhraseWindow` | field | private | 3454-3454 | 1 | 7 | C5 | 0 | 0 | 0 |
| `recoveryKeyStoredByServerCopy` | method | public | 3462-3472 | 11 | 18 | C5 | 0 | 0 | 0 |
| `_dropPendingRecoveryPhrase` | method | private | 3474-3478 | 5 | 6 | C5 | 0 | 0 | 0 |
| `onRecoveryPhraseEnrolled` | field | public | 3484-3484 | 1 | 6 | C5 | 0 | 0 | 0 |
| `onIdentityResetStatus` | method | public | 3487-3508 | 22 | 24 | C5 | 0 | 0 | 0 |
| `onIdentityResetPending` | method | public | 3512-3519 | 8 | 11 | C5 | 0 | 0 | 0 |
| `onIdentityResetCancelled` | method | public | 3523-3530 | 8 | 11 | C5 | 0 | 0 | 0 |
| `onIdentityResetCancelResult` | method | public | 3533-3539 | 7 | 9 | C5 | 0 | 0 | 0 |
| `_recoveryKeySetResult` | field | private | 3542-3542 | 1 | 3 | C5 | 0 | 0 | 0 |
| `recoveryKeySetResult` | property | public | 3543-3543 | 1 | 1 | C5 | 0 | 0 | 0 |
| `hasIdentityBackup` | property | public | 3549-3549 | 1 | 6 | C5 | 0 | 0 | 0 |
| `_hasIdentityBackup` | field | private | 3550-3550 | 1 | 1 | C5 | 0 | 0 | 0 |
| `hasRecoveryPhrase` | property | public | 3556-3556 | 1 | 6 | C5 | 0 | 0 | 0 |
| `_hasRecoveryPhrase` | field | private | 3557-3557 | 1 | 1 | C5 | 0 | 0 | 0 |
| `accountLocked` | property | public | 3565-3565 | 1 | 8 | C5 | 0 | 0 | 0 |
| `_accountLocked` | field | private | 3566-3566 | 1 | 1 | C5 | 0 | 0 | 0 |
| `markAccountLocked` | method | public | 3570-3575 | 6 | 9 | C5 | 0 | 0 | 0 |
| `requestAccountLockStatus` | method | public | 3583-3591 | 9 | 16 | C5 | 0 | 0 | 0 |
| `_lockStatusWaiters` | field | private | 3593-3593 | 1 | 2 | C5 | 0 | 0 | 0 |
| `_answerLockStatusWaiters` | method | private | 3595-3602 | 8 | 9 | C5 | 0 | 0 | 0 |
| `ownIdentityPublished` | property | public | 3608-3610 | 3 | 8 | C3 | 0 | 0 | 0 |
| `_ownBundleAcked` | field | private | 3611-3611 | 1 | 1 | C3 | 0 | 0 | 0 |
| `_ownBundleExists` | field | private | 3612-3612 | 1 | 1 | C3 | 0 | 0 | 0 |
| `ownIdentityConfirmedPublished` | property | public | 3623-3623 | 1 | 11 | C3 | 0 | 0 | 0 |
| `_ownIdentityConfirmed` | field | private | 3624-3624 | 1 | 1 | C3 | 0 | 0 | 0 |
| `recoveryKeyLegacy` | property | public | 3630-3630 | 1 | 6 | C5 | 0 | 0 | 0 |
| `_recoveryKeyLegacy` | field | private | 3631-3631 | 1 | 1 | C5 | 0 | 0 | 0 |
| `onRecoveryKeySet` | method | public | 3633-3650 | 18 | 19 | C5 | 0 | 0 | 0 |
| `clearRecoveryKeySetResult` | method | public | 3652-3656 | 5 | 6 | C5 | 0 | 0 | 0 |
| `_applyResetDeadline` | method | private | 3658-3666 | 9 | 10 | C5 | 0 | 0 | 0 |
| `onOwnIdentityReplaced` | method | public | 3673-3698 | 26 | 32 | C3 | 0 | 0 | 0 |
| `onOneTimePreKeysUploaded` | method | public | 3701-3703 | 3 | 5 | C2 | 0 | 0 | 0 |
| `onPreKeyBundleResponse` | method | public | 3709-3737 | 29 | 34 | C2 | 0 | 0 | 0 |
| `_settleBundleWaiter` | method | private | 3739-3755 | 17 | 18 | C2 | 0 | 0 | 0 |
| `onOwnKeyBundleStatus` | method | public | 3770-3866 | 97 | 111 | C3 | 0 | 0 | 0 |
| `_hydrateIdentityResetState` | method | private | 3874-3908 | 35 | 42 | C5 | 0 | 0 | 0 |
| `_spendingCompletedReset` | field | private | 3910-3910 | 1 | 2 | C5 | 0 | 0 | 0 |
| `_maybeSpendCompletedReset` | method | private | 3919-3943 | 25 | 33 | C5 | 0 | 0 | 0 |
| `_spendCompletedResetOnGate` | method | private | 3945-3972 | 28 | 29 | C5 | 0 | 0 | 0 |
| `_pendingOwnBundleCheck` | field | private | 3974-3974 | 1 | 2 | C2 | 0 | 0 | 0 |
| `_checkServerIdentity` | method | private | 3980-4007 | 28 | 33 | C3 | 0 | 0 | 0 |
| `onPreKeysLow` | method | public | 4009-4010 | 2 | 3 | C2 | 0 | 0 | 0 |
| `_replenishOneTimePreKeys` | method | private | 4020-4062 | 43 | 52 | C2 | 0 | 0 | 0 |
| `onSessionRebuildNeeded` | method | public | 4079-4097 | 19 | 35 | C1 | 0 | 0 | 0 |
| `onConnect` | method | public | 4107-4148 | 42 | 51 | C9 | 0 | 0 | 0 |
| `onDisconnect` | method | public | 4154-4162 | 9 | 14 | C9 | 0 | 0 | 0 |
| `markE2EInitialized` | method | public | 4165-4167 | 3 | 5 | C9 | 0 | 0 | 0 |
| `clearAll` | method | public | 4171-4240 | 70 | 73 | C9 | 0 | 0 | 0 |
| `revokeForPasscodeLock` | method | public | 4255-4268 | 14 | 28 | C8 | 0 | 0 | 0 |
| `onPasscodeLockRevoke` | field | public | 4275-4275 | 1 | 7 | C8 | 0 | 0 | 0 |
| `onPasscodeLockRestore` | field | public | 4276-4276 | 1 | 1 | C8 | 0 | 0 | 0 |
| `restoreAfterPasscodeUnlock` | method | public | 4287-4295 | 9 | 19 | C8 | 0 | 0 | 0 |
| `getIdentityFingerprint` | method | public | 4298-4299 | 2 | 4 | C3 | 0 | 0 | 0 |
| `getPeerIdentityFingerprint` | method | public | 4302-4303 | 2 | 4 | C3 | 0 | 0 | 0 |
| `loadPeerIdentityVerification` | method | public | 4319-4332 | 14 | 29 | C3 | 0 | 0 | 0 |
| `acknowledgePeerIdentity` | method | public | 4345-4394 | 50 | 62 | C3 | 0 | 0 | 0 |
| `_fetchServedAccountIdentity` | method | private | 4406-4442 | 37 | 48 | C3 | 0 | 0 | 0 |
| `_servedIdentityByHandle` | method | private | 4451-4467 | 17 | 25 | C3 | 0 | 0 | 0 |
| `_servedDeviceIdHints` | method | private | 4480-4494 | 15 | 27 | C4 | 0 | 0 | 0 |
| `_fetchBundleAnswer` | method | private | 4505-4537 | 33 | 43 | C2 | 0 | 0 | 0 |
| `dismissOwnIdentityReplaced` | method | public | 4540-4543 | 4 | 6 | C3 | 0 | 0 | 0 |
| `clearEncryptionKeys` | method | public | 4550-4562 | 13 | 19 | C9 | 0 | 0 | 0 |
| `_forgetAccountFiles` | method | private | 4569-4592 | 24 | 30 | C9 | 0 | 0 | 0 |
| `dispose` | method | public | 4595-4610 | 16 | 18 | C9 | 0 | 0 | 0 |
| `_expireShared` | method | private | 4622-4634 | 13 | 24 | C10a | 0 | 0 | 0 |
| `_cancelPendingFetches` | method | private | 4636-4655 | 20 | 21 | C9 | 0 | 0 | 0 |

### Inventory: `EncryptionKeepKeys (extension, part file)` (`frontend/lib/providers/encryption/encryption_provider.keep_keys.dart:46-305`, 5 members)

`lines` = the member's own LSP range. `ext` = `lines` plus the doc comments and blank lines between the previous member's end and this member's start (what the concern tables sum). `lib` = count of vendored-library type names in the body (comments stripped); `sig` = references to the four Signal stores or `_storage`; `kv` = references to the content-store handle.

| member | kind | vis | range | lines | ext | concern | lib | sig | kv |
|---|---|---|---|---|---|---|---|---|---|
| `continueWithoutWords` | method | public | 50-59 | 10 | 13 | C5 | 0 | 0 | 0 |
| `finishKeepKeys` | method | public | 63-68 | 6 | 9 | C5 | 0 | 0 | 0 |
| `holdOwedEnrolmentOffer` | method | public | 79-88 | 10 | 20 | C5 | 0 | 0 | 0 |
| `restoreKeptKeys` | method | public | 104-124 | 21 | 36 | C5 | 0 | 0 | 0 |
| `_restoreKeptKeys` | method | private | 126-304 | 179 | 180 | C5 | 0 | 0 | 0 |

## Doc drift

| doc | says | code at HEAD |
|---|---|---|
| `docs/plans/2026-11-24-signal-grade-gap.md:87` | B3 evidence at `encryption_service.dart:380-385`, `:593-608` | `_demoteKeyChangeIfMuted` is `encryption_service.dart:727-761`; `isTrustedIdentity` is `signal_stores.dart:692-747` (the doc is dated against `32dc6cf0`) |
| `docs/plans/2026-11-24-signal-grade-gap.md:103`, `:180` | `encryption_service.dart` 5,768; `encryption_provider.dart` 4,052; `services/encryption/` 6,212 | 7,254; 4,705 + 305; 6,414 (`wc -l`) |
| `frontend/docs/e2e-invariants.md:27` | "Use `getDecryptedContentMany` (ONE reload per pass)"; callers "MUST fall through to `getDecryptedContent`" | `EncryptionService.getDecryptedContentMany` (`encryption_service.dart:4629`) has one non-test caller, `allLocalMessageRecords` (`:5128`); `EncryptionProvider` has no member of that name (`rg`: 0 hits) |
| `frontend/docs/e2e-invariants.md:22` | "`_pendingSendContent` stores tempId → plaintext/media metadata" | no identifier `_pendingSendContent` in `frontend/lib` (`rg`: 0 hits) |
| `frontend/docs/e2e-invariants.md:9` | the `clearAllKeys` comment about `DualStorage.readAll()` merging both storages is obsolete | the comment is still there (`encryption_service.dart:6836`); doc and code agree that it is wrong |
| `frontend/CLAUDE.md:36` | "`EncryptionService` (Signal)" | 39.8% of the class by lines is the message record store and box state store (section 2) |
| `sealed_web_content_kv.dart:20-21` (class doc) | "the three plaintext-bearing key families" are sealed | `_familyKey` (`:96-98`) lists 17 families |
| `native_content_store.dart:29-31` (class doc) | "the three plaintext-bearing key families" | `isSealedKey` (`:126-131`) has four; its own doc (`:123`) says four |
| `encryption_provider.dart:626-627` (comment) | "libsignal_protocol_dart 0.7.4 session_builder.dart:139" | vendored version is `0.8.2+umbra.1` (`PATCHES.md` §1, §2.2) |
| `encryption_provider.dart:163-164` (field doc) | `_decryptedContentCache` is "Used when history decrypt hits DuplicateMessageException" | `e2e-invariants.md:48`: "no history decrypt pass exists" since Phase 4 step 5; the field's present readers were not traced |

## Not verified

- **Concern of each member.** Assigned from the member's signature, the first line of its doc comment, its position in the file's sections and the mechanical body scan (`lib`/`sig`/`kv` columns). Bodies were read in full only for the members cited by line in sections 3, 4, 5 and 10. A member whose body does something its doc and scan do not show may be in the wrong row.
- **Field read/write matrix.** Regex over source lines; a write through an alias, a cascade (`..`) on another line, or a callee is not seen. The reset columns were read by hand for `clearAll`, `clearAllKeys`, `_forgetAccountRam`, the switch block and the fields in the not-reset tables; the other rows are script output.
- **Control flow of the gate before decrypt** was read for `box.dart:160-246` only. For `box_friend_read.dart`, `box_sibling_read.dart`, `first_contact_receive.dart` and `first_contact_accept.dart` only the line order of the gate call and the decrypt call was checked.
- **Tests as evidence for the seam.** No test body was read except the title at `encryption_service_wipe_race_test.dart:72`. Which test pins which coupling is not established; section 8 is name matching only.
- **ENC-01, ENC-02, EC-16:** structural readings; nothing was executed, no failing case was produced.
- **Coupling #10** ("not finished" after a spent ratchet key relies on the replay row): inferred from the code order, stated by no comment or doc line found.
- **Web key prefixes.** The `flutter.` SharedPreferences prefix on web is stated by `e2e-invariants.md:27`, not read in code. Which rows are sealed is taken from the two regexes, not from running either store.
- **`services/encryption/**` roles** come from header comments and class names; the 20 hand-written files' bodies were not mapped (only `signal_stores.dart:54-130`, `:688-760`, `:962-966`, the three lock files, and the cited lines of the content stores were read).
- **Growth attribution** uses a regex member finder on historical revisions; 102 service and 12 provider added lines are unattributed, and a member that changed concern since would be counted under its HEAD concern.
- **`ff4e9146` = 0.2.93 and `32dc6cf0` = 0.2.100** are taken from the task; their subjects are docs commits and were not matched to a version by me.
- **LSP completeness.** 237 of 352 result files carry the tool's note that textual occurrences exist outside the result. The ones inspected (4) were same-named members of the other class or comments; the rest were not inspected.

## Commands used

- `wc -l` on the class files and `frontend/lib/services/encryption/*` (sizes; 6,414 total).
- `lsp request --query textDocument/documentSymbol --file <file> --timeout 180` ×3 → `tools/enc/ds_*.json`; `tools/enc/inv.py` → `inv.tsv` (800 symbols, 694 class members).
- `tools/enc/classmap.py` + `apply.py` → `classified.tsv`; `signals.py` (body scan) → `signals.tsv`; `gen.py` → concern tables with the reconciliation check, inventory, vendored table, lock call sites, caller tables, derived lists.
- `tools/enc/fields.py` → `fields.json` (195 fields: 96 + 99); `wsites.py <class>:<field> …` for write sites.
- `lsp references --file <file> --line <n> --symbol <name> --timeout 120`, 352 sequential calls → `tools/enc/erefs/`; one retry by hand (`diagStorageSets`, symbol on the line after the LSP start line).
- `rg`/`grep -n` for: lock call sites and `fireplace-e2e` names; `e2e_${…}` key literals; `_drainSessionOps()`, `_staleAccount(`, `_userId = `, `_sessionTails`; decrypt / gate / store call sites in `providers/messaging/`; `libsignal` imports; e2e-invariants line numbers of the quoted bullets.
- `git show <sha>:<path> | wc -l` for the five commits; `git log --oneline --grep`; `git log --format='%h %ad %s' 32dc6cf0..HEAD -- <files>`; `tools/enc/growth.py` (`git diff -U0 <c>^ <c> -- <file>`).
- `tools/enc/tests.py` (member-name search and `test(` counts over 435 test files).
- The output file was assembled from `tools/enc/template.md` and the generated `tools/enc/frag_*.md` fragments.

## Verification pass

Re-checked against the code lines (not against notes) before this file was written; what changed:

| claim | re-read at | result |
|---|---|---|
| order inside `decrypt`: replay read → ratchet → replay write, all inside the session lock | `encryption_service.dart:3528-3563`, `:4222-4275` | holds; added that a failed replay write is swallowed (coupling #2) |
| inbound order and who enforces it | `box.dart:104-117`, `:119-246`; `box_store.dart:299-352`; `decrypt.dart:320-335` | holds; `removeRawReplay` is conditional on `finished`, not on the store alone (a refused or duplicate frame also drops the row) — wording of #5 fixed |
| outbound order | `send.dart:872-884`, `:916`; `box_send.dart:286-406`, `:463-481`, `:546-560`; `box_local_rows.dart:140-166` | holds; added that `_keepBoxUnsent` is conditional (`send.dart:878`) and that the encrypt call sits in `_sealBoxFrames` |
| logout resets the service | `encryption_provider.dart:4171-4240`; `connection_provider.lifecycle.dart:158-170`; `connection_provider.dart:352-362` | my working assumption that logout resets the service did NOT hold: only `releaseRestoreHold` is called (`:4197`); section 3 is written around the four real reset paths |
| `_releaseLinkHold` (script: `NO`) | `encryption_service.dart:386-390`, `:2913-2915` | the script missed it; it is released through `releaseRestoreHold`, conditionally — row written by hand |
| `_sessionBuilds` reset | `encryption_provider.dart:4550-4562`, `:4636-4655` | cleared by account deletion only, not by `clearAll` — moved into the not-reset table |
| `_wireClaims` not reset | `encryption_service.dart:5055-5085` | not reset but guarded by `userId` — marked as guarded |
| `identityMinted` not reset | `encryption_provider.dart:204-208` | the provider clears it; the script (service file only) had missed that write |
| session-lock membership | `encryption_service.dart:3187-3253`, `:3976-4017`, `:4045-4070` | holds; the script's lock table had dropped `encrypt` (`:3471`) and `_initialize` (`:2133`) because their lines begin with `final`; regex fixed, 26 rows now |
| `clearAllKeys` does not drain session work | `encryption_service.dart:6825-6902`; `rg "_drainSessionOps\(\)"` | holds |
| ENC-01 / ENC-02 | `session_cipher.dart:101-121`, `:124-151`; `signal_stores.dart:962-966` | hold as structure |
| ENC-19 / ENC-20 | `encryption_service.dart:3426-3439`, `:6950`, `:6972-6989` | hold |
| EC-15 fields | `encryption_service.dart:1590-1612`, `:2535-2549`, `:6889-6897` | hold; `_ownIdentitySince` is now reset first (`:1593`), the other four are not |
| B3 one layer | `signal_stores.dart:692-747`; `encryption_service.dart:727-776`, `:2018-2040`; `box.dart:188-246` | holds |
| caller counts | 5 members by `rg` against LSP; the "textual occurrence" warnings of 3 result files read | equal; doc-comment references (255) were first counted as callers — now split into their own column |
| classification | `_discardResidueAndMint` `:2323-2371`, `_linkUnsettledKey` `:4116` | two members moved (C5 → C3, C4 → C5); tables regenerated; totals still reconcile |
| growth sums | per-commit `+/−` against `wc -l` deltas | equal (+1,486, +653) |
| field matrix writes | rendered rows `_peersWithChangedIdentity` (`encryption_service.dart:402`, mutated at `:2024`), `_sessionTails` (`:3437`) | the first render showed `written in: -` for collections changed only through `.add`/`.remove`/`.clear`; the write test in `tools/enc/fields.py` was fixed and the two field tables regenerated |
| `getDecryptedContentMany` callers | `tools/enc/erefs/service_getDecryptedContentMany_4629.txt`; `encryption_service.dart:5128` | one caller; recorded under Doc drift |

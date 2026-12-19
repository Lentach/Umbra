# PR 2.2-3 `ProfileSync`: design "no signal" (master `777188e7`)

**Verdict up front:** no rule-4 signal is needed, and no `PeopleSink` port is needed. Every `notifyListeners()` and every friends/chat-list provider call in `messaging_provider.profile.dart` sits in the READ half: `_takeFriendProfile` :286-306, `_takeOwnProfile` :310-323, `_afterProfileChange` :327-331. That half reads no profile field. It stays in the shell as an inbound-dispatch arm, and moves with `InboundReader` in 2.4, which needs a signal there anyway. The SEND half (:38-279) holds all 7 fields and contains zero notifications. That half moves.

All paths below are relative to `frontend/lib/`. `profile.dart` means `providers/messaging/messaging_provider.profile.dart`, and `shell` means `providers/messaging_provider.dart`.

## 1. Interface, ports, construction

```dart
// services/messaging/profile_sync.dart (no provider import; direction-clean)
enum ProfileReset { freshConnect, signOut }

typedef ProfilePhotoScale = Future<Uint8List?> Function(Uint8List picked);
typedef FriendSeal = Future<({BoxFrame? frame, FriendPermit? permit})> Function(
    int user, int device, ContactOutbound to, String json);

/// The sending half of decision 138: the own photo's change, the weekly
/// upload, the owed `profile` frames. Never notifies.
abstract interface class ProfileSync {
  Future<ProfilePhotoOutcome> setOwn(Uint8List picked);   // was setOwnProfilePhoto :38
  Future<ProfilePhotoOutcome> removeOwn();                // was removeOwnProfilePhoto :49
  Future<void> sync();                                    // was syncOwnPhoto :66
  Future<void> refreshIfStale();                          // was _refreshOwnPhotoIfStale :103
  ProfilePhotoScale get scale;                            // test seam, was profilePhotoScaler
  set scale(ProfilePhotoScale f);
  void reset(ProfileReset kind);
}

final class BoxProfileSync implements ProfileSync {
  BoxProfileSync({
    required AccountView account,   // userId (:164), disposed (:69,:79,:130,:200)
    required SignalPort signal,     // isE2EReady (:69,:165), cachedDeviceList (:201)
    required BoxLinkSource box,     // profilePhotos (:39,:50,:67,:104,:146), outbox (:162)
    required FrameSender frames,    // sessionUsable :245, isPaused :249, noteAnswer :271
    required OwnDeviceEncrypt sealOwn,      // typedef services/box/box_siblings.dart:14
    required OwnLiveDevices ownDevices,     // typedef services/box/box_siblings.dart:25
    required FriendSeal sealFriend,
    ProfilePhotoScale scale = ProfilePhotoCodec.scale,
  });
}
```

**Two one-line additions to release-1 interfaces** (inside `services/messaging/`, not the encryption layer):
- `AccountView`: add `bool get disposed;`. `AccountScope` already has it (`account_scope.dart:28`). It is the only `AccountView` implementer.
- `SignalPort`: add `bool get isE2EReady;`. The adapter body is `provider?.isE2EReady ?? false`, so `!_signal.isE2EReady` reproduces `enc == null || !enc.isE2EReady` (profile.dart :69, :165). `EncryptionSignalPort` is the only implementer (`signal_port.dart:41`). `EncryptionProvider.isE2EReady` is at `providers/encryption_provider.dart:192`.

**Correction to the brief:** `_sendProfileFrame` does not use FrameSender `admit` or `deliver`. It uses `sessionUsable` (:245), `isPaused` (:249) and `noteAnswer` (:271), and it delivers through the shell's `_deliverFriend` (:264 → `box_friend_read.dart:472-483`). The module keeps a private, non-`async` copy of `_deliverFriend` (6 lines). `FrameSender.deliverOne` (`frame_sender.dart:379-389`) is NOT a drop-in replacement:
- For a sibling frame (permit null) it calls `outbox.deliver`.
- `_deliverFriend` calls `gate.deliverFriend(permit: null)`.
- The two are equal on `BoxSession` (`services/box/box_session.dart:476-480`) but not on the test fake `_GatedOutbox` (`test/providers/messaging_provider_profile_photo_test.dart:59-61`, which fails a null permit).

**Construction (shell, next to `_frames`, `shell:506-513`):**
```dart
late final ProfileSync _profile = BoxProfileSync(
  account: _account, signal: _signal, box: _boxLinks, frames: _frames,
  sealOwn: encryptForOwnDevice, ownDevices: ownLiveDevices, sealFriend: _sealFriend);
```
`sealOwn`, `ownDevices` and `sealFriend` are the same tear-offs `ConnectionProvider` already hands `BoxSession` (`providers/connection_provider.dart:566-569`). They are called directly with `await`, as today (:171, :257, :258), so no hop is added or removed.

`_sealFriend` (`box_friend_read.dart:457-468`) is handed over rather than re-implemented. Inlining its permit and encrypt would remove one `async` frame, which is a microtask change.

**Public members, decision: they stay as shell forwards; screens and tests do not switch.** P must not rise. Switching `screens/user_card_photo_actions.dart:37,40` would need a public `profile` getter: +1 for the getter, −2 for the two methods, so net −1. But it would also edit the 7 test bodies of `messaging_provider_profile_photo_test.dart` that call `h.provider.setOwnProfilePhoto` / `removeOwnProfilePhoto` / `syncOwnPhoto` (10 call lines: :126,154,168,180,185,211,218,232,245,247), which means 7 ledger rows to save one P. Not worth it. The forwards stay in the trimmed `extension MessagingProfile`, non-`async`:
```dart
Future<ProfilePhotoOutcome> setOwnProfilePhoto(Uint8List picked) => _profile.setOwn(picked);
Future<ProfilePhotoOutcome> removeOwnProfilePhoto() => _profile.removeOwn();
Future<void> syncOwnPhoto() => _profile.sync();
```
`profilePhotoScaler` (`shell:538-540`) becomes a `@visibleForTesting` getter/setter pair that forwards to `_profile.scale`. A pair, not a setter alone, because of the VGA lint `avoid_setters_without_getters`. It counts once in P, as the field did. The existing setUp `..profilePhotoScaler = …` (profile_photo_test :119) stays byte-identical.

## 2. State it owns

| Field | Today | Moves to |
|---|---|---|
| `profilePhotoScaler` | `shell:539-540` | `BoxProfileSync.scale` (constructor default `ProfilePhotoCodec.scale`) |
| `_announcingProfile` | `shell:544` | `_announcing` |
| `_profileAnnounceAgain` | `shell:545` | `_announceAgain` |
| `_syncingProfile` | `shell:548` | `_syncing` |
| `_profileSyncAgain` | `shell:549` | `_syncAgain` |
| `_profileFilesChecked` | `shell:552` | `_filesChecked` |
| `_profileSent` | `shell:557` | `_sent` |

Code that moves out of `profile.dart`:
- `setOwnProfilePhoto` :38-46, `removeOwnProfilePhoto` :49-55, `syncOwnPhoto` :66-85, `_syncOwnPhotoOnce` :87-97, `_refreshOwnPhotoIfStale` :103-113, `_announceOwnPhoto` :120-138;
- `_profileOwedFor` :143 (a `static const`, so not in libraryVars);
- `_announceOwnPhotoOnce` :145-156, `_fanOutProfile` :161-224, `_sendProfileFrame` :228-279.

The `enc` parameter of `_sendProfileFrame` (:229) is never read in its body and is dropped.

What stays in the shell, and why:
- `_newestPhoto` :9-15 is a library function. Its only other reader is first contact (`first_contact_accept.dart:203`), which is 2.5 scope.
- `_takeFriendProfile` :286-306, `_takeOwnProfile` :310-323 and `_afterProfileChange` :327-331 carry the two notifies and the two provider calls (§6). They read only `_boxLinks.profilePhotos` / `.friends`, no profile field, so leaving them does not leave state on the shell. Their callers are dispatch arms of the reader: `box.dart:347` and `box_sibling_read.dart:232`.
- The 3 forwards and the scaler pair (§1).
- `onBoxContactsChanged` (`shell:526`) and `_conversationsProvider` (`shell:175`): only `_afterProfileChange` uses them, so no `PeopleSink` port is needed.

## 3. Reset table (`reset(ProfileReset kind)`, one exhaustive switch)

| Kind | Shell line reproduced | Module effect |
|---|---|---|
| freshConnect | `shell:1050` `_profileSent.clear();` and `:1051` `_profileFilesChecked = false;` (inside `onConnect(false)`, after `_calmHolds.clear()` :1049) | `_sent.clear(); _filesChecked = false;` The call is placed at :1050, replacing the 2 lines. |
| signOut | `shell:1113` and `:1114` in `clearAll` (after `_calmHolds.clear()` :1112) | Same two writes. The call is placed at :1113. |
| reconnect | `onConnect(true)` branch `shell:1053-1077` touches nothing of profile | No kind and no call; the shell calls nothing, as today. |
| disconnect | `onDisconnect` `shell:1083-1090`: nothing | No kind. |
| dispose | `dispose` `shell:1168-1185`: nothing. In-flight passes stop on `_account.disposed` (:79, :130, :200), which `_account.dispose()` (:1169) sets. | No kind. The module reads `AccountView.disposed` on the same object. |

The 4 run flags are reset by no kind. They are released only in `finally` (:83, :136), as today. `scale` is never reset. Placement: the writes sit among synchronous statements with no `await` and no notify between `:1049` and `:1079` / `:1140`, so the order inside that block is not observable.

## 4. Call sites changed

- **`shell`:**
  - Fields :535-557 become the `_profile` field plus the scaler pair (−7 fields).
  - The resets at :1050-1051 and :1113-1114 become 1 call each.
  - `onReady` :382 is unchanged: it still calls the `syncOwnPhoto` forward.
- **`box_friend_read.dart:559`** (`unawaited(syncOwnPhoto())` in `onBoxReady`): unchanged; it calls the forward.
- **`_refreshOwnPhotoIfStale()` → `_profile.refreshIfStale()`**, 4 sites: `first_contact.dart:131`, `first_contact_accept.dart:37`, `:200`, `first_contact_receive.dart:133`. Today each is an `await` of an `async` method, and the moved method has an identical `async` body, so the hop count is the same.
- **`box.dart:347` and `box_sibling_read.dart:232`:** unchanged (the read half stays).
- **`ConnectionProvider`:** 0. **Screens:** 0 (`user_card_photo_actions.dart:37,40` keep the forwards).
- **Existing test files:** 0 body edits, 0 setUp edits, so **no §7 ledger row**. `test/support/messaging_shell.dart` gains one helper that attaches a `ProfilePhotos` link (`BoxLinks(outbox: box, profilePhotos: p)`, as `signIn` does at :405). That is wiring, not a body.
- **New test files:** `test/services/messaging/profile_sync_test.dart` (module) and `test/providers/messaging_shell_profile_sync_test.dart` (shell reset), plus `test/support/profile_sync_fakes.dart`. The support file holds the three seal closures over `ScriptedSendEncryption` (`test/support/box_send_fakes.dart:88`) and a real `FrameSender`, built as in `frame_sender_test.dart:95-102`. It never imports the provider.
- **`scripts/messaging-fields.json`:** −7 state, +`_profile` under modules. Baseline updated. `scripts/messaging-mutants.mjs` gains the §8 faults.
- **Commits:**
  - C1: interface and `ProfileReset`, plus adapter part `messaging_provider.profile_sync_adapter.dart` (`_ProfileSyncAdapter implements ProfileSync`, non-`async` forwards to the old extension methods, `reset` over the old fields), plus the 4 first-contact sites and the 2 reset calls.
  - C2: tests through a `@visibleForTesting ProfileSync get profileSyncForTest` (temporary P+1, removed in C3).
  - C3: `BoxProfileSync`, the two interface additions, the code moved, the adapter, getter and fields deleted. The module test changes in setUp only.

## 5. Still reaching the shell at merge

| Dependency | Where it lives | Removed by |
|---|---|---|
| `sealOwn` = `encryptForOwnDevice` tear-off | `box_sibling_read.dart:382-410` | 2.5 (sibling sync owns its other callers: `box_alive.dart:108`, `box_relay.dart:152`, `box_sync.dart:127`, `first_contact_relay.dart:25`); `BoxSession`'s copy goes in 3.2 (`BoxPeerCrypto`) |
| `ownDevices` = `ownLiveDevices` tear-off | `box_sibling_read.dart:418-434` | 2.5 (same; callers `box_alive.dart:91`, `box_sync.dart:65`, `first_contact.dart:89`, `first_contact_relay.dart:60`) |
| `sealFriend` = `_sealFriend` tear-off (→ `encryptForFriend` :375, `_sealOnSession` :404) | `box_friend_read.dart:457-468` | 2.5 (first contact is its other caller: `first_contact_end.dart:39,154`, `first_contact_friend.dart:28`); `encryptForFriend`'s `BoxSession` wiring goes in 3.2 |

The list is NOT empty: 3 entries, all crypto plumbing that 5+ other parts share. Getting it to empty here means moving `encryptForOwnDevice`, `ownLiveDevices`, `encryptForFriend`, `_sealOnSession` and `_friendDeviceIsLive`, about 120 lines. It also means extending `SignalPort` with `getVerifiedDeviceList`, `ensureSession` and `markSessionRebuild`, and rewiring `connection_provider.dart:566-569`. That touches 12 call sites in 9 files outside this PR's scope, so it is rejected for this PR.

No closure reaches the friends or chat-list providers, and no signal is used.

## 6. Notifications

`notifyListeners()` appears in `profile.dart` at :320 and :330. :3 is a comment. Both stay:
- :320 is in `_takeOwnProfile`, after `photos.takeSibling` (:318) and the log (:319). It stays in the shell, at the same place.
- :330 is in `_afterProfileChange`, after `onBoxContactsChanged?.call()` (:328) and `refreshChats()` (:329), called at :303 after `photos.takeFriend` (:298). It stays in the shell, at the same place.

The moved code (:38-279) contains no `notifyListeners`, no `onBoxContactsChanged` and no `_conversationsProvider`. So:
- rule 4 needs no signal;
- the notification-order tests (`messaging_shell_notifications_test.dart`) see the same stack;
- the 2.0 byte-identical set is untouched.

**The rejected alternative:** moving the read half and returning an outcome for the shell to act on. That needs `await _profile.takeFriend(...)` in the shell and then a notify. The notify would then run one microtask after the module's future completes, no longer in the same continuation as `photos.takeFriend`, which breaks rule 4's "same stack".

## 7. Numbers (counted from the files above, `wc -l` style)

- **ΔL ≈ −245 (range −235 to −255).**
  - `profile.dart` goes from 332 lines to about 86: header 5, `_newestPhoto` 11, extension doc and declaration about 6, 3 forwards with short docs about 12, the scaler pair moves to the shell, read half :281-331 = 51, close 1. That removes about 246 lines.
  - `shell`: the fields block :535-557 (23 lines) becomes `_profile` with a doc (about 12) plus the scaler pair with a doc (about 6), so about −5. Resets −2. Import +1.
  - First-contact sites 0.
- **ΔS = −7.**
- **ΔW = 0.**
- **ΔP = 0:** `setOwnProfilePhoto`, `removeOwnProfilePhoto`, `syncOwnPhoto` and `profilePhotoScaler` stay by name. C2's test getter is +1 and is gone in C3.
- **ΔM = +1** (`_profile`). It carries all 7 fields and about 240 lines of logic that reads them, so it is not a bare wrapper.
- **libraryVars = 0.**
- **Release check:** S goes 66 → 59 from this PR; with 2.2-1 (−8) and 2.2-2 (−4) that is 47, which meets ≤ 48. For L, this PR gives about −245 of the −911 the release needs. Keeping the read half costs about 50 lines against a full move.

## 8. Mutants for commit 2 (module tests via `profileSyncForTest`; ids proposed `Q01…`)

| Id | Fault (exact) | Red test (new) |
|---|---|---|
| Q01 | delete `if (_profileSent.contains(key)) return true;` :239 | "a device that took the frame is not sent it again on the next pass while the debt stays" |
| Q02 | move `_profileSent.add(key);` :273 above `if (outcome != BoxSendOutcome.taken) return false;` :272 | "a frame the box refused stays owed and goes on the next pass" |
| Q03 | delete the `isPaused` block :249-252 | "a device paused by a full queue gets no profile frame" (pause seeded through the shared FrameSender) |
| Q04 | delete `_frames.noteAnswer(user, device, outcome);` :271 | "a `full` answer pauses the device: the next pass skips it" |
| Q05 | `>` → `<` at :150 (`_profileOwedFor`) | "a reference uploaded 15 days ago is marked announced with no frame sent" |
| Q06 | delete `_profileAnnounceAgain = true;` :122 | "a change that lands during an announce gets one more pass" (fan-out held on a completer) |
| Q07 | delete `_profileSyncAgain = true;` :71 | "a sync asked during a sync runs one more pass" |
| Q08 | delete `_profileFilesChecked = true;` :94 | "missing files are fetched once until a fresh-connect reset" |
| Q09 | `reset(signOut)` omits `_sent.clear()` (adapter in C2) | "after reset(signOut) a device that took the frame is sent it again" |
| Q10 | delete `if (device == mine.self) continue;` :177 | "no frame is sealed to this device itself" |
| Q11 | `mode: BoxSendMode.quiet` → `mode: null` :268 | "every profile frame is stored quiet" |
| Q12 | swap the `sibling ?` branches :256-258 | "a sibling's frame is sealed by the own-device seal and goes without a permit" |
| Q13 | `if (outcome == ProfilePhotoOutcome.done)` → `!=` :44 | "a failed set announces nothing" |
| Q14 | remove the `try`/`on Object` around :107 | "a refresh that throws never fails its caller" |

Shell mutant (shell test through `MessagingEntryPoints`; debt kept by `shell.box.full.add(2)`):
- **R-Q1:** **delete the freshConnect call at :1050**. Red: "a friend device that took the photo frame is sent it again after a fresh connect and after clearAll, not after a reconnect".
- **R-Q2:** delete the signOut call at :1113, red in the same file.

## 9. Risks (device-visible) and their catch

1. **Readiness or account read through ports instead of captured locals** (:68 `enc`, :163 `enc`). If a different `EncryptionProvider` were wired mid-pass, the module would read the new one. In the app there is one instance (`main.dart` Provider tree; `conversations_screen.dart:282` sets it). Caught by: module test "E2E not ready: sync returns, sends nothing, and a later sync still runs", which also kills a stuck `_syncing`.
2. **A forward made `async`, or the refresh wrapped,** shifts first-contact request/accept timing by a turn. Caught by: existing first-contact suites plus the 2.0 order tests. Rule 5 is held: all forwards use `=>`.
3. **Sibling delivery taking `deliverOne` instead of the `_deliverFriend` copy** gives a different outcome on a gated stand-in. Caught by: Q12's test asserting the null-permit sibling path goes through `deliverFriend` exactly as today.
4. **The module built with its own `FrameSender`** gives profile frames a separate pause book, so they are sealed to a full queue. Caught by: Q03/Q04 tests, which seed the pause through a message send on the same `FrameSender`.
5. **Reset dropped or misplaced:** after logout and login, or an account switch, a friend never gets the photo again, or the files are never re-fetched. Caught by: R-Q1/R-Q2 shell tests.
6. **The scaler forward not reaching the module:** the real codec runs on fake bytes, gives `unreadable`, and the photo set fails. Caught by: existing `messaging_provider_profile_photo_test.dart` "a new photo is uploaded once…" (:124), unchanged.
7. **The read half accidentally moved or reordered:** friend avatars stop refreshing in the lists, or the own avatar does not repaint. Caught by: the read half is out of the diff (`box.dart:347`, `box_sibling_read.dart:232` untouched), plus the existing friend/sibling profile receive tests.

Device drive: set, change and remove the own photo on web with a friend's Samsung and a linked sibling online. Then put the friend's device offline, reconnect, and check that the owed frame arrives. Then log out and back in, and check that the photo still reaches the friend.

## 10. Verdict on the constraint

Yes, I would pick this cut even without the constraint.
- The `PeopleSink` port and the signal in plan row 2.2-3 exist only because the plan put the read half in ProfileSync. That half is a dispatch arm of the inbound reader: it is called from `box.dart:347` / `box_sibling_read.dart:232`, owns no state and reads no moved field.
- Moving it now buys about 50 L for one hand-written signal and one 2-method port that 2.4 would re-plumb anyway, since the reader has the same notify problem at 20+ other sites.

What I would change without the constraint: nothing in the cut. Two follow-ups are owed:
1. In 2.5, fold `_deliverFriend` and the module's copy into `FrameSender` (one delivery rule; `deliverOne` differs only for a null permit on a gate outbox).
2. In 2.5 / 3.2, move the three seal functions behind `SignalPort`, so §5 goes empty.

The honest cost of this design: §5 is not empty (3 crypto tear-offs) and ΔL is about 245, not about 300.

## Facts (re-opened on `777188e7`)

- `profile.dart` is 332 lines. `notifyListeners()` is only at :320 and :330 (:3 is a comment). `onBoxContactsChanged` and `_conversationsProvider` are only at :328-329.
- `_sendProfileFrame` param `enc` (:229) is unused in its body (:237-278).
- Profile fields are at `shell:539-540,544,545,548,549,552,557`. They are reset only at `shell:1050-1051` (fresh connect) and `:1113-1114` (`clearAll`). Reconnect, `onDisconnect` and `dispose` do not touch them.
- `profilePhotoScaler` is set only by `test/providers/messaging_provider_profile_photo_test.dart:119`, in setUp.
- `syncOwnPhoto` is called by `shell:382` (onReady), `box_friend_read.dart:559` (`onBoxReady`) and tests :218, :247.
- `_refreshOwnPhotoIfStale` is called by `first_contact.dart:131`, `first_contact_accept.dart:37,200` and `first_contact_receive.dart:133`.
- `BoxSession.deliver` is `deliverFriend(permit: null)` (`box_session.dart:476-480`). `_GatedOutbox.deliverFriend` fails a null permit (profile_photo_test :59-61). That is why `deliverOne` (`frame_sender.dart:385`) is not a drop-in replacement for `_deliverFriend` (`box_friend_read.dart:479-482`).
- `AccountView` lacks `disposed` (`account_scope.dart:3-11`); `AccountScope.disposed` is at :28. `SignalPort` lacks `isE2EReady` (`signal_port.dart:7-35`). Each has exactly one implementer in `lib/` and `test/`.
- `OwnDeviceEncrypt` / `OwnLiveDevices` / `FriendEncrypt` typedefs: `services/box/box_siblings.dart:14,25` and `box_friends.dart:14`. `ConnectionProvider` hands the same shell methods to `BoxSession` at `connection_provider.dart:566-569`.
- The metrics script counts P per name, with a getter/setter pair counted once (`scripts/messaging-metrics.mjs` header). The baseline is S 66, W 10, M 7, P 119, libraryVars 1 (`scripts/messaging-metrics-baseline.json`).

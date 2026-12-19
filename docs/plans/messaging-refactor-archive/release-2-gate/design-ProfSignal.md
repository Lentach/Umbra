# PR 2.2-3 `ProfileSync` with a `PeopleSink` port — design (ProfSignal)

Master `777188e7`, every line below re-opened there. Paths: `MP` = `frontend/lib/providers/messaging_provider.dart`, `PR` = `frontend/lib/providers/messaging/messaging_provider.profile.dart`, `BFR` = `…/messaging_provider.box_friend_read.dart`, `FS` = `frontend/lib/services/messaging/frame_sender.dart`.

**Verdict first.** The plan row (plan §3 step 2.2: "still reaching the shell: needs the signal of rule 4") is wrong: the moved code seals through THREE shell functions (`ownLiveDevices` PR:171, `encryptForOwnDevice` PR:257, `_sealFriend` PR:258). They are the box session's peer crypto (`connection_provider.dart:569-571` hands the same three to `BoxSession`) and cannot move in a profile PR without dragging ~150 lines of first-contact/sibling sealing, `_boxOnlyPeer` and 5 new `SignalPort` members with them. So this design ships ONE listed shell dependency (`PeerSeal`, 3 members) plus the allowed listen-only signal. And the brief's note is half wrong: `_sendProfileFrame` uses FrameSender `sessionUsable` / `isPaused` / `noteAnswer` (PR:245,249,271), NOT `admit`, and it delivers through the shell's `_deliverFriend` (PR:264, BFR:472), not `FrameSender.deliver`.

## 1. Interface

New file `frontend/lib/services/messaging/profile_sync.dart` (no `part of`, never imports `MP`):

```dart
enum ProfileReset { freshConnect, signOut }          // only the kinds the shell calls (2.1-3 precedent, SendReset)

/// The newest of [refs] (highest counter). Was library-private `_newestPhoto` (PR:9-15);
/// first_contact_accept.dart:203 reads it too, so it becomes public top-level.
ProfilePhotoRef? newestPhoto(Iterable<ProfilePhotoRef?> refs);

abstract interface class ProfileSync {               // commit 1: the adapter implements it
  Future<ProfilePhotoOutcome> setOwn(Uint8List picked);   // PR:38
  Future<ProfilePhotoOutcome> removeOwn();                // PR:49
  Future<void> sync();                                    // PR:66 (syncOwnPhoto)
  Future<void> refreshOwnIfStale();                       // PR:103
  Future<bool> takeFriend(int senderId, String plaintext);// PR:286
  Future<bool> takeOwn(String plaintext);                 // PR:310
  void reset(ProfileReset kind);
}

final class BoxProfileSync implements ProfileSync {   // commit 3: the real code
  BoxProfileSync({required AccountView account, required SignalPort signal,
      required BoxLinkSource box, required FrameSender frames,
      required PeerSeal seal, required PeopleSink people,
      Future<Uint8List?> Function(Uint8List picked) scaler = ProfilePhotoCodec.scale});
  final ShellNotice changed = ShellNotice();          // rule-4 signal (§6)
  @visibleForTesting
  Future<Uint8List?> Function(Uint8List picked) scaler;   // was MP:539-540
}
```

Ports (all new files in `services/messaging/`):

```dart
/// people_sink.dart — the friends list and the chat list as profile sync tells them.
abstract interface class PeopleSink {
  void contactsChanged();   // today `onBoxContactsChanged?.call()` (PR:328) -> FriendsProvider.onContactsChanged
  void chatsChanged();      // today `_conversationsProvider?.refreshChats()` (PR:329)
}
final class AppPeopleSink implements PeopleSink {
  AppPeopleSink(this._chats);
  void Function()? onContactsChanged;                 // the ONE holder of the friends callback (was MP:526)
  final ConversationsChatDirectory _chats;            // the ONE holder of ConversationsProvider stays the directory
  @override void contactsChanged() => onContactsChanged?.call();
  @override void chatsChanged() => _chats.provider?.refreshChats();
}

/// peer_seal.dart — sealing one frame on a session that exists. LISTED shell dependency (§5).
abstract interface class PeerSeal {
  Future<({int self, Set<int> live})?> ownLiveDevices();                 // box_sibling_read.dart:418
  Future<BoxFrame?> sealForSibling(int device, String json);             // encryptForOwnDevice, box_sibling_read.dart:382
  Future<({BoxFrame? frame, FriendPermit? permit})> sealForFriend(
      int user, int device, ContactOutbound to, String json);           // _sealFriend, BFR:457
}

/// shell_notice.dart — a module's "the shell must notify now". NOT ChangeNotifier
/// (it swallows a listener's throw, plan §2 rule 4); NOT named *Signal* (Signal = the protocol here).
final class ShellNotice {
  void Function()? _listener;
  void listen(void Function() listener) { assert(_listener == null); _listener = listener; }
  void raise() => _listener?.call();                  // no try: the throw reaches the raiser's stack
}
```

`FrameSender` gains `deliverFriend(BoxOutbox, ContactOutbound, Uint8List, {BoxSendMode? mode, FriendPermit? permit})`: BFR:470-482 moved VERBATIM. It is NOT `deliverOne` (FS:379-389): `deliverOne` routes a null permit to `outbox.deliver`, `_deliverFriend` routes it to `gate.deliverFriend(permit: null)`. Same on `BoxSession` (box_session.dart:477-480 `deliver` IS `deliverFriend(permit: null)`), different on a gated fake (`messaging_provider_profile_photo_test.dart:55-60` answers `failed` for a null permit). Keep both.

`AccountView` gains `bool get disposed;` (AccountScope already has it, `account_scope.dart:25-26`): the loops test `_account.disposed` (PR:69,79,130,200); `isLive(own)` would also stop on an account switch = behaviour change. `SignalPort` gains `bool get isE2EReady;` + `EncryptionSignalPort` forward `=> provider!.isE2EReady` (PR:69,166). No encryption-layer file is edited.

Who constructs (in `MP`, next to `_frames` MP:506-513):
```dart
late final AppPeopleSink _people = AppPeopleSink(_chats);
late final ProfileSync _profile = BoxProfileSync(account: _account, signal: _signal, box: _boxLinks,
    frames: _frames, seal: _ShellPeerSeal(this), people: _people)..changed.listen(notifyListeners);
```
(`late`: every raise goes through `_profile`, so the listener is registered before the first raise.) `_ShellPeerSeal` is a private class in `MP` (not a part) whose three members forward without `async` to `ownLiveDevices()`, `encryptForOwnDevice(d, json)`, `_sealFriend(u, d, to, json)`.

## 2. State it owns

| Field | Today | In the module |
|---|---|---|
| `profilePhotoScaler` | MP:538-540 | `scaler` (test seam, public mutable) |
| `_announcingProfile` | MP:544 | `_announcing` |
| `_profileAnnounceAgain` | MP:545 | `_announceAgain` |
| `_syncingProfile` | MP:548 | `_syncing` |
| `_profileSyncAgain` | MP:549 | `_syncAgain` |
| `_profileFilesChecked` | MP:552 | `_filesChecked` |
| `_profileSent` | MP:557 | `_sent` |
| `_profileOwedFor` (static const) | PR:143 | `static const` there |

`onBoxContactsChanged` (MP:526, wiring) moves into `AppPeopleSink.onContactsChanged`; the shell keeps the NAME as a getter/setter pair forwarding to `_people` so `connection_provider.dart:704` and the 10 `onBoxContactsChanged?.call()` sites in first_contact*.dart stay byte-identical.

Stays on the shell: nothing of profile sync. The public members `setOwnProfilePhoto`, `removeOwnProfilePhoto`, `syncOwnPhoto` and `profilePhotoScaler` stay as SHELL FORWARDS (non-`async` one-liners in the class body). Decision: callers do NOT switch. The screen gets the shell by `context.read<MessagingProvider>()` (`user_card_screen.dart:160` → `user_card_photo_actions.dart:37,40`). To reach the module it would need a new public getter (P+1) or a new provider in the app tree, and 10 test-body calls (`messaging_provider_profile_photo_test.dart:126,154,168,180,185,211,218,232,245,247`) would each need a ledger row. P gains nothing (−3 +1). They go in phase 3, when the modules get their own place in the app tree.

## 3. Reset table

`reset(kind)` = one exhaustive switch, both kinds: `_sent.clear(); _filesChecked = false;`.

| Shell event | Today | Module |
|---|---|---|
| fresh connect | MP:1050 `_profileSent.clear()`, MP:1051 `_profileFilesChecked = false` | `_profile.reset(ProfileReset.freshConnect)` at the same place (after MP:1049 `_calmHolds.clear()`, before MP:1052) |
| reconnect | nothing (MP:1053-1077) | not called |
| sign-out (`clearAll`) | MP:1113, MP:1114 | `_profile.reset(ProfileReset.signOut)` after MP:1112, before MP:1115 |
| disconnect | nothing (MP:1083-1090) | not called |
| dispose | nothing (MP:1168-1184) | not called |
| never reset | the 4 loop latches (cleared only by `finally`, PR:83,136) and the scaler | same |

## 4. Call sites changed

Shell parts (9 files, 16 lines): `messaging_provider.box.dart:347` → `_profile.takeFriend`; `box_sibling_read.dart:232` → `_profile.takeOwn`; `first_contact.dart:131`, `first_contact_accept.dart:37,200`, `first_contact_receive.dart:133` → `_profile.refreshOwnIfStale()`; `first_contact_accept.dart:203` `_newestPhoto` → `newestPhoto`; `MP:382` and `BFR:559` → `_profile.sync()`; `first_contact_end.dart:44,202`, `first_contact_friend.dart:37` → `_frames.deliverFriend`; MP:1050-1051 and MP:1113-1114 → reset calls; MP:524-557 field block rewritten; part directive MP:99 deleted; `PR` deleted; BFR:470-482 deleted.
`ConnectionProvider`: 0. Screens: 0. Modules: `frame_sender.dart` (+`deliverFriend`), `account_scope.dart` (+`disposed` on the view), `signal_port.dart` (+`isE2EReady`).
Tests: new `test/services/messaging/profile_sync_test.dart`, new shell test `test/providers/messaging_shell_profile_test.dart`, new support `test/support/profile_sync_fakes.dart` (never imports the provider: `RecordingPeopleSink`, `FakePeerSeal` over `SendEncryption`). **Existing test bodies edited: none.** `messaging_provider_profile_photo_test.dart:119` (setUp) keeps working through the `profilePhotoScaler` forward. No §7 ledger row.

Commits: (1) interface + ports + `ShellNotice` + `AppPeopleSink` (with the `onBoxContactsChanged` forward) + `FrameSender.deliverFriend` + `AccountView.disposed` + `SignalPort.isE2EReady` + adapter part `messaging_provider.profile_adapter.dart` (`_ProfileAdapter implements ProfileSync`, forwards non-`async` to the old extension methods; `reset` writes the two old fields) + every call site above + `@visibleForTesting ProfileSync get profileSyncForTest`. (2) module tests through `profileSyncForTest`. Observation lives in setUp: `events` gets `'notify'` from `h.provider.addListener`, `'contacts'` from `h.provider.onBoxContactsChanged`, `'chats'` from a `ConversationsProvider` subclass whose `refreshChats` records (wired via `setConversationsProvider`). Recorded mutants. (3) `BoxProfileSync` = PR verbatim on its own fields, adapter, getter and `PR` deleted. Test diff: imports + setUp only (setUp builds `BoxProfileSync` over `EncryptionSignalPort()..provider = SendEncryption`, a real `FrameSender`, a `BoxLinkHolder`, `FakePeerSeal` and `RecordingPeopleSink(events)`, and `..changed.listen(() => events.add('notify'))`).

## 5. Still reaching the shell at merge

| Dependency | Why | Removed by |
|---|---|---|
| `PeerSeal` → `_ShellPeerSeal(this)` → `ownLiveDevices`, `encryptForOwnDevice`, `_sealFriend` (→ `encryptForFriend`, `_sealOnSession`, `_friendDeviceIsLive`, `_boxOnlyPeer`) | The box session's peer crypto. It has 20+ other callers (first contact, sibling sync, alive, relay, `BoxSession` wiring) | The PR that moves that crypto out of the shell: plan 2.5 (sibling sync + first contact are its last shell callers), at the latest 3.2 `BoxPeerCrypto`, which then implements `PeerSeal`. Must be written into plan §3 row 2.2-3 |
| `changed.listen(notifyListeners)` | rule 4, owner item 3 | Not a dependency: the shell LISTENS (allowed) |

## 6. Notifications

The moved code has 2 `notifyListeners()` (the script counts 64 sites now). Both stay synchronous and in the same stack, with nothing between the state write and the raise:
- PR:320 (`_takeOwnProfile`, after `await photos.takeSibling` true) → `changed.raise()` at the same place.
- PR:330 (`_afterProfileChange`, reached from PR:303) → `_people.contactsChanged(); _people.chatsChanged(); changed.raise();`, the exact order of PR:328-330 (friends notify, chat list notify, messaging notify).

The listener is `notifyListeners` itself (a tear-off, no wrapper, no `try`). So a throw (debug assert on a disposed notifier, a listener's own throw) reaches the box read exactly as today. ChangeNotifier's catch sits inside `notifyListeners` and was already there, so it is the same. The script's notify-site count drops 64 → 62. Rule 4's "63" (now 64) counts places, so the lead records the 2 as "now raised by ProfileSync". The plan's count then stays honest.

## 7. Numbers (measured base: `node scripts/messaging-metrics.mjs` on 777188e7: L 11,420, S 66, W 10, M 7, P 119)

- **ΔS −7** (the 7 fields of §2) → 59.
- **ΔW −1** (`onBoxContactsChanged` → `AppPeopleSink`; `messaging-fields.json` wiring list) → 9.
- **ΔM +2** (`_profile`, `_people`). Each comes with logic that uses its data: all of PR; `contactsChanged` / `chatsChanged`.
- **ΔP 0**: 3 methods + `profilePhotoScaler` + `onBoxContactsChanged` keep their names. The script counts a getter/setter pair as one name (`messaging-metrics.mjs:21-23`). `profileSyncForTest` is +1 in commits 1-2 only.
- **libraryVars 0** (`_profileOwedFor` is `const`).
- **ΔL ≈ −310 ±20**: −332 (PR) −23 (MP:535-557) −13 (BFR:470-482) −1 (part line) −2 (reset lines) +29 (`_profile` field + 4 forwards) +7 (pair + `_people`) +22 (`_ShellPeerSeal`) → 11,420 → ~11,110. Release 2 needs ≤ 10,500, so 2.2-1 (`box_receipts.dart`, 548 lines) and 2.2-2 (`box_actions.dart`, 988 lines) must supply ~−610.

## 8. Mutants (commit 2; each `find`→`replace` in the adapter-era code)

| Id | Fault | Red test |
|---|---|---|
| PS01 | PR:239 drop `if (_profileSent.contains(key)) return true;` | "a partial announce resends only to the device that did not take it" (device 1 taken, device 2 no session → session added → `sync()` → device 1 gets 0 new frames) |
| PS02 | PR:249-252 `_frames.isPaused` → `!_frames.admit` (spends the probe) / check removed | "a paused device is skipped and stays owed" |
| PS03 | PR:245 drop the `sessionUsable` check | "no session → no frame, no pre-key fetch" |
| PS04 | PR:122 drop `_profileAnnounceAgain = true` | "a second change during an announce is announced once more" (second ref's rev reaches every device) |
| PS05 | PR:71 drop `_profileSyncAgain = true` | "a sync asked during a sync runs one more pass" |
| PS06 | PR:94 drop `_profileFilesChecked = true` | "`fetchMissing` runs once per process" |
| PS07 | adapter `reset` skips `_profileSent.clear()` | "after reset(signOut) a device that took the frame is sent it again" |
| PS08 | adapter `reset(freshConnect)` skips `_profileFilesChecked = false` | "after reset(freshConnect) the files are looked for again" |
| PS09 | PR:150 `>` → `<` | "a reference owed 15 days is let go without a frame" |
| PS10 | PR:294 friend check removed | "a non-friend's frame is refused, nothing notified" |
| PS11 | PR:328/329 swapped | "a friend's new photo tells contacts, then chats, then the shell" (`events == ['contacts','chats','notify']`) |
| PS12 | PR:330 removed | same test |
| PS13 | PR:319-320 notify moved outside the `if` | "a sibling frame that changes nothing notifies nothing" |
| PS14 | `FrameSender.deliverFriend` gets `when permit != null` (= `deliverOne`) | "a sibling's frame goes through the gated outbox's `deliverFriend` with no permit" (gated fake records the call) |
| PS15 | PR:69 `!enc.isE2EReady` dropped | "sync before E2E is ready sends and uploads nothing" |
| PS16 | `ShellNotice.raise` wrapped in `try {} catch (_) {}` (commit 3 re-run) | "a listener's throw fails `takeOwn`" |

The ledger runs on commit 2 (adapter era) AND again on commit 3, because commit 3's setUp swaps the shell's real seal for `FakePeerSeal`, and a too-lenient fake would let a kill turn into a survive.

## 9. Risks on a device and the test that catches each

1. **Sibling frames delivered through `deliverOne` instead of `_deliverFriend`.** No change on the real `BoxSession`, but it would silently diverge if `BoxSession.deliver` ever stops being `deliverFriend(permit: null)`. PS14.
2. **Probe spent.** Using `admit` for `isPaused` would spend a full queue's probe on a photo (E93a). PS02.
3. **Notification lost or reordered.** The friends list or the chat row would keep the old photo until the next rebuild. PS11/PS12/PS13 plus the shell test (`takeFriend` through `consumeBoxEntry` notifies the shell once).
4. **Exception swallowed.** A debug assert after dispose would no longer reach the box read, and the read would count the frame as taken. PS16.
5. **`_sent` survives a sign-out.** A new account on this device would skip devices of the old account's keys (same `user:device:rev`). PS07 plus the shell test "`clearAll` leaves profile sync reset; reconnect keeps it" (mutants: delete the reset call in `clearAll`; add one to the reconnect branch).
6. **`enc` read per call, not captured once.** `_fanOutProfile` captured `enc` (PR:163); the port reads `provider!` each time. It differs only if `setEncryptionProvider` (called from `conversations_screen.dart:282`) swaps the instance mid-fan-out. [INFERENCE] same instance in practice; accepted, no test.
7. **Liveness semantics.** `disposed` vs `isLive`: PS15 + "dispose during the friend loop stops it" (PR:200).
8. **Upgrade/rollback:** RAM-only state, no wire or persisted change. The device drive sets a photo, removes it, and receives a friend's and a sibling's photo (web + emulator).

## 10. Verdict on my constraint

Yes to the signal, without the constraint too: a hand-written `ShellNotice` is the only way to keep both the throw path and the order, and the moved code has only 2 notify sites. One change I would make: rename "signal" to *notice* everywhere in the plan. This codebase already has `SignalPort`/`SignalSender` meaning the protocol, and a `ProfileSignal` beside `SignalPort` misleads a reader. All three release-2 modules should share ONE `ShellNotice` file. Whichever of 2.2-1/2.2-3 lands first creates it.

`PeopleSink` as a port: yes, but only as a 2-method sink whose friends half is the moved wiring field. It must not be a new holder of `FriendsProvider` or `ConversationsProvider`, or it repeats the 2.1-3 double-holder finding.

What I would change without the constraint: the honest cost of this PR is the `PeerSeal` dependency, not the notifications. I would ask the owner to either (a) accept 2.2-3 with that one listed dependency (this design), or (b) move the sealing (`encryptForFriend`, `_sealOnSession`, `_friendDeviceIsLive`, `encryptForOwnDevice`, `ownLiveDevices`; ~150 lines, 5 new `SignalPort` forwards, 20+ call sites) into `FrameSender` as its own structural PR BEFORE 2.2-3. Then ProfileSync merges with nothing reaching the shell, and the move also helps the L target. I recommend (a) now and (b) as the first PR of 2.5. Folding (b) into 2.2-3 would make a "profile" PR rewire the first-contact and box-session seal paths, which is exactly the size of blast the per-PR budget exists to avoid.

## Facts (re-opened on 777188e7)

- L is **11,420**, not 11,411 (the F4 fix after `525638a5`). S 66, W 10, M 7, P 119, 64 notify sites (`node scripts/messaging-metrics.mjs`).
- `_sendProfileFrame` takes `enc` (PR:229) and never uses it.
- PR uses FrameSender `sessionUsable`/`isPaused`/`noteAnswer` (PR:245,249,271); no `admit`, no `deliver`. Delivery is the shell's `_deliverFriend` (BFR:472-482).
- `_deliverFriend` ≠ `FrameSender.deliverOne` for a null permit (BFR:479 vs FS:385). Equal only on `BoxSession` (box_session.dart:477-480).
- `_newestPhoto` (PR:9) is also read by `first_contact_accept.dart:203`.
- `_refreshOwnPhotoIfStale` has 4 call sites outside PR in 3 files (first_contact.dart:131, first_contact_accept.dart:37,200, first_contact_receive.dart:133).
- `syncOwnPhoto` callers: MP:382 (`onReady`), BFR:559 (`onBoxReady`), user tests; screens call only set/remove (`user_card_photo_actions.dart:37,40`).
- `onBoxContactsChanged` is wired only at `connection_provider.dart:704` and read at 10 first-contact sites (first_contact 3, accept 3, end 1, receive 3); no test assigns it.
- `ConversationsProvider.refreshChats` notifies only when the chat set changed (`conversations_provider.dart:131-133`); `FriendsProvider.onContactsChanged` always notifies (`friends_provider.dart:243`).
- The reset lines are MP:1050-1051 (fresh) and MP:1113-1114 (clearAll); reconnect, `onDisconnect` and `dispose` never touch profile state.
- `AccountView` has no `disposed` (`account_scope.dart:3-12`). `SignalPort` has no `isE2EReady` (`signal_port.dart:6-38`).

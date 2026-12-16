The design below supersedes my previous message: the extra pass corrected three points (rotation guard, test-edit sizing, the remaining two fakes). Nothing was run or written; every claim is from reading the code.

# Seam C, EVENTS design: `BoxEvents` + `BoxCommands` + `BoxLink`

Paths under `frontend/lib/`; `S/` = `services/box/`, `M/` = `providers/messaging/messaging_provider.`, `CP` = `providers/connection_provider.dart`, `CPb` = `providers/connection/connection_provider.box.dart`, `T/` = `frontend/test/`.

## 1. Interface
```dart
// S/box_signal.dart: a synchronous listenable, deliberately NOT a dart:async Stream
abstract interface class BoxEvent<T> { BoxSub listen(void Function(T) on); }
abstract interface class BoxSub { void cancel(); }
final class BoxSignal<T> implements BoxEvent<T> { void emit(T v); } // emitter stays private to the box
// emit: snapshot of listeners, registration order, on the emitter's stack and zone; a throw reaches the emitter.
// S/box_events.dart: what the box tells the app
abstract interface class BoxEvents {
  BoxOffers get offers;                      // frame offered: exactly one reader, answers a Future
  BoxEvent<void> get ready;                  // first request-queue publish succeeded
  BoxEvent<void> get journalJudged;          // first judged drain of this session
  BoxEvent<void> get addressesLabelled; BoxEvent<void> get readsIdle;
  BoxEvent<void> get firstContactsChanged;
}
abstract interface class BoxOffers {
  BoxSub claim(Future<bool> Function(BoxOffer) read); // a second live claim throws StateError; cancel un-claims
  bool get claimed;                                    // replaces `_inbox.consumer != null`
}
typedef BoxOffer = ({BoxInboxEntry entry, ContactRecord? peer});
// S/box_commands.dart: the ONE command interface (umbrella over today's four)
abstract interface class BoxCommands
    implements BoxOutbox, BoxSiblingLink, BoxFriendLink, BoxFirstContactLink {
  void drainInbox(); Future<void> drainInboxSettled();
}
abstract interface class BoxPort { BoxEvents get events; BoxCommands get commands; }
// S/box_peer_port.dart: queries the box asks; they return values, so they cannot be events
abstract interface class BoxPeerPort {
  Future<BoxFrame?> sealForOwnDevice(int device, String json, {bool fresh});
  Future<BoxFrame?> sealForFriend(int user, int device, String json, {bool fresh, FriendPermit? permit});
  bool calmHeld(int friend); String? anchorOf(int peer);
  Future<bool> friendSessionUsable(int user, int device); Future<bool> friendAnswered(int user, int device);
  Future<({int self, Set<int> live})?> ownLiveDevices();
  Future<Set<int>?> friendLiveDevices(int user); Future<Set<int>?> cachedFriendLiveDevices(int user);
  Future<Set<int>?> friendRevokedDevices(int user);
  Future<Map<String, dynamic>?> ownDeviceList(); Future<bool> lookupFriendAddresses(int user);
}
// S/account_gate.dart: everything the box needs from "the account side" (the phase 5 seam)
abstract interface class AccountGate {
  BoxEvent<int?> get ready; BoxEvent<void> get answered; BoxEvent<void> get lost;
  BoxEvent<Object?> get requestQueueSet; BoxEvent<Object?> get ownRequestQueues;
  void publishRequestQueue({required String sid, required String sealPub});
  void askOwnRequestQueues(); void confirmSession();
}
class BoxSession implements BoxPort, BoxCommands {
  BoxSession({required BoxClient box, required ContactStore store, AccountGate? account, BoxPeerPort? peers,
    QueueSeal? seal, BoxPushSource? push, DateTime Function()? now}); // both null = retire-only session (CPb:106-110)
}
// lib/messaging/box_link.dart: the messaging-side module; no `part of`, no MessagingProvider
final class BoxLink implements BoxEvents {
  BoxLink();
  BoxCommands? get commands; BoxMediaFetcher? get media; ProfilePhotos? get photos; BoxSiblingAlive? get alive;
  void attach(BoxPort port, {required BoxMediaFetcher media, required ProfilePhotos photos, required BoxSiblingAlive alive});
  void detach();                    // nulls commands/media/photos, cancels forwarders; KEEPS alive
  void reset(BoxLinkReset kind) {}  // freshConnect | reconnect | clearAll: a deliberate no-op
}
```
- **Listeners see events through `BoxLink`**, which is itself a stable `BoxEvents`: modules subscribe once for the life of the app, and `attach` subscribes forwarders to the current session.
- **`reset` is a no-op on purpose.** None of the three reset lists touches the seven box fields (`MP:1044-1179`); only `_unwireBox` clears them, and it skips `boxAlive` (`CPb:208-216`).
- **With a gate, the constructor does what `CP:543-544` does today:** hold subscribes, set `holdOnLoss`, and route a held connection to `gate.confirmSession` (`S/box_session_connection.dart:186-197`).

## 2. Usage
- **`ConnectionProvider`:** `CP:527-614` becomes: build `BoxSession(account: gate, peers: peerPort, …)`; `link.attach(session, …)`; subscribe `firstContactsChanged` for friends then conversations (`CP:597-600`). It names no `MessagingProvider` method for the box. `_unwireBox` becomes `link.detach()`.
- **Facade:** one member, `final BoxLink box = BoxLink();`, replaces seven public fields (`MP:497-551`). `sendMessage`, `consumeBoxEntry`, `onConnect`, `clearAll`, `kickSendPumps`, `messages`, `addListener` are untouched.
- **Messaging modules** take `BoxLink`, or a narrower `BoxOutbox` / `BoxEvents`, in their constructor: reader `link.offers.claim((o) => reader.consume(o.entry, o.peer))`; pump `link.journalJudged.listen((_) => pump.kickAll())`.
- **UI:** `screens/privacy_safety_screen.dart:245` becomes `m.box.commands?.onBox ?? false`. `BoxLink` never notifies; the one `notifyListeners()` of `onBoxReady` stays in the `ready` handler (`M/box_friend_read.dart:573-574`).
- **Test without `MessagingProvider`:**
```dart
test('idle reaches the listener on the emitter stack; detach stops it and keeps alive', () {
  final port = FakeBoxPort();                 // real BoxSignals, recording commands
  final link = BoxLink()..attach(port, media: media, photos: photos, alive: alive);
  final seen = <String>[];
  link.readsIdle.listen((_) => seen.add('idle'));
  port.readsIdle.emit(null); seen.add('after');
  expect(seen, ['idle', 'after']);            // red if delivery is deferred by a microtask
  link.reset(BoxLinkReset.clearAll);
  expect(link.commands, same(port.commands)); // red if clearAll starts nulling the route
  link.detach(); port.readsIdle.emit(null);
  expect(seen, ['idle', 'after']); expect(link.commands, isNull); expect(link.alive, same(alive));
});
```

## 3. State it owns
- **Leaves `messaging_provider.dart`, into `BoxLink`:** `boxOutbox`, `boxSiblings`, `boxFriends`, `boxFirstContact` (collapsed into `commands`), `boxMedia`, `profilePhotos`, `boxAlive` (`MP:497,502,508,514,519,545,551`).
- **Leaves `BoxSession`'s public surface:** five callback fields (`S/box_session.dart:254,258,262,955`; `S/box_session_wiring.dart:19`), twelve setters (`S/box_session_wiring.dart:10-119`, `S/box_session.dart:225`), `emit` (`S/box_session.dart:90`), `holdSubscribes` and `confirmSessionWith`.
- **Stays in `BoxSession`:** the latches `_journalJudged`, `_labelled`, `_published` and every guard, because replacing the object is what resets them. `BoxInbox.consumer` and `onReadsIdle` stay internal fields (`S/box_inbox.dart:72,77`), so `box_inbox_test.dart` is unchanged.
- **Stays on `MessagingProvider`, for other seams:** `_calmHolds` (`MP:493`), `_boxOwedDue`, the pump sets, `_currentUserId`, and `_emit` for `requestSessionRebuild` (`M/decrypt.dart:388,407`).

## 4. What it hides
That four interfaces and three helper objects are one account session; that a session is replaced on a user switch and kept on a same-user reconnect (`CP:518,626`); the `ContactStore` lookup added to each offer (`CP:560-563`); that some setters re-run passes (`S/box_session_wiring.dart:10-13,37-69`); how many `BoxClient`s sit below (the on-hold socket split would land behind `BoxSession` with no event change); which transport carries `setRequestQueue` and `getOwnRequestQueues`.

## 5. The 17 closures, and phase 5
| Today (`CP` line) | Becomes | Kind |
|---|---|---|
| `consumer` :560 | `events.offers.claim`; the session adds the peer record | event with reply |
| `onBoxReady` :588 | `events.ready` | event |
| `onJournalJudged` :590 | `events.journalJudged` | event |
| `onAddressesLabelled` :593 | `events.addressesLabelled` | event |
| `onReadsIdle` :595 | `events.readsIdle` | event |
| `onFirstContactsChanged` :597 | `events.firstContactsChanged`, two listeners in order | event |
| `encryptForOwnDevice` :565, `encryptForFriend` :568 | `BoxPeerPort.sealForOwnDevice` / `sealForFriend` | query |
| `calmHeld` :571, `friendSessionUsable` :574, `friendAnswered` :582 | `BoxPeerPort`, same names | query |
| `ownLiveDevices` :566, `friendLiveDevices` :572, `cachedFriendLiveDevices` :573, `ownDeviceList` :578, `friendRevokedDevices` :579 | `BoxPeerPort`, same names | query |
| `friendAddressLookup` :576 | `BoxPeerPort.lookupFriendAddresses` | query |

None of the 17 is a command. Commands run the other way: `BoxCommands` for messaging → box, and three former extras for box → account: `emit` (`CP:530`) becomes `AccountGate.publishRequestQueue` / `askOwnRequestQueues`, `_confirmSessionForBox` (`CP:544`) becomes `AccountGate.confirmSession`, `anchorOf` (`CP:535`) becomes a `BoxPeerPort` query.

**Phase 5** is new adapters for two ports; `BoxSession`, `BoxLink` and the messaging modules do not change. "Do not build" costs nothing: the phase 3 adapters stay.
- `setRequestQueue`, `getOwnRequestQueues` and the hold/confirm coupling: `AccountGate`. A box-native gate must still confirm the session before any subscribe (issues #205 and #206).
- Own device list: the four list queries. `searchUsers`: `lookupFriendAddresses`. `fetchPreKeyBundle`: inside the two `seal…` queries; the fetch itself goes through the encryption layer's emit callback (`CP:631`), which can be re-pointed without editing the layer.
- `requestSessionRebuild` is not called by the box; it joins the same account port when the inbound seam moves.

## 6. Where a stream would add a hop
| Fire site | Today | `StreamController` | This design |
|---|---|---|---|
| `ready` (`S/box_session_queues.dart:32`) | direct call inside the account-socket handler; first statement is `notifyListeners()` | async: the notification moves to a microtask after the handler returns | `BoxSignal.emit`, same stack |
| `journalJudged` (`S/box_session.dart:147`, after `await _reads`, `S/box_inbox.dart:135-136`) | `_kickAllPumps` runs synchronously to its first await (`M/box_pump.dart:94-100`) | async: a send can run before the kick reads its state | same stack |
| `addressesLabelled` (`S/box_session_connection.dart:60`) | direct, before the `.then` that drains (`:21-26`) | order against that drain is no longer fixed by the code | same stack |
| `readsIdle` (`S/box_inbox.dart:342`) | inside the read-chain step, "never between two queued reads" (`:74-76`) | may land after the next read starts, changing receipt batching (`M/box_receipts.dart:51-65`) | same stack |
| `offers` (`S/box_inbox.dart:361`) | `await read(entry)` | cannot return a value | `claim` stores the reader; `BoxLink`'s forwarder is a non-`async` closure returning the reader's own future, so no hop |

`StreamController(sync: true)` is also rejected: it runs the listener in the zone of `listen`, not of the emitter; it sends a listener's throw to the zone handler (today a throw in `onReadsIdle` is recorded as `BOX_CONSUME_FAILED`, `S/box_inbox.dart:344-348`); it throws on a re-entrant add. An async `asStream()` view is offered only for `firstContactsChanged`, which fires after awaits (`S/box_session_retire.dart:103-108`) into two idempotent UI refreshes.

## 7. Migration (each PR: interface and adapter over old code, characterization tests with mutants, then the move)
1. **PR C1, events on `BoxSession`.** Adapter: a `BoxEvents` whose `listen` assigns today's fields. Mutants: judged fires on every drain; idle fires between reads; delivery through `scheduleMicrotask`; `claimed` always true. Tests that change: the `consumer` and `onAddressesLabelled` lines in `T/services/box/box_session_friends_test.dart:433,440,912,2220,2269`, `box_session_siblings_test.dart:220,439,703,827` (`consumer = null` mid-test becomes `sub.cancel()`), `box_session_test.dart:415`. The source-regex test `T/providers/connection_provider_labelled_wiring_test.dart:16-40` is replaced by a behavioural test (fake port emits, pump kicked), with a ledger entry: mutant "labelled not subscribed" red before and after.
2. **PR C2, `BoxPeerPort` by constructor.** Adapter: a temporary part of `MessagingProvider` forwarding to `M/box_friend_read.dart:200,212,375,508,523,533`, `M/box_sibling_read.dart:382,418`, `M/first_contact_friend.dart:134`, `MP:236`. Mutants: `calmHeld` always false; `cachedFriendLiveDevices` falls back to a fetch. Test cost: the helpers at `box_session_friends_test.dart:433-454` and `box_session_siblings_test.dart:220-222` build a mutable `FakeBoxPeerPort` (setUp-only), but about 25 lines in test bodies re-assign a query mid-test (`calmHeld` at `:1408,1910,…,2438`, `ownDeviceList` at `:1801,2161`) and each needs a ledger entry. `box_session_siblings_test.dart:499` wires `encryptForOwnDevice` late and relies on the setter's `_swap.run()`; it needs a rewrite or a `peersChanged()` command. Final home of the port needs `_currentUserId` and `_calmHolds` owned by their own modules; until then this PR stops at the adapter.
3. **PR C3, `BoxLink`.** Adapter: getters and setters over the seven fields. Mutants: `clearAll` nulls the route; `detach` drops `alive`; `detach` keeps `media`. 20 test files assign the fields (the count includes `T/support/box_send_harness.dart:518` and the composer test `T/widgets/input/chat_input_bar_attachment_test.dart:310`, where `composer-media.md` applies), plus `privacy_safety_screen.dart:245`.
4. **PR C4, messaging subscribes itself.** `ConnectionProvider` drops every `messaging.` tear-off at `CP:560-595`. `onBoxReady`, `onBoxReadsIdle` and the eleven query methods leave the facade as their modules land, so the forward count falls. The four fakes keep working: they override `refreshBoxDeviceLists`, `clearAll`, `onConnect`, `isPartnerTyping`, `isPartnerRecordingVoice`, `notifyListeners`, none of which this seam moves.
5. **PR C5, `AccountGate`.** Adapter over `emit` and the five call-ins (`CP:770,790`; `providers/connection/connection_provider.events.dart:202,204`; `connection_provider.plaintext_sweep.dart:95`). Mutants: no hold at construction; `lost` does not hold again; `ready` emitted after `_accountReady = true` (today before, `CP:770-771`). Tests `T/providers/connection_provider_box_test.dart:973,1044,1074,1126` stay unchanged.

## 8. Risks
- **Lost latch.** If `attach` runs after `start()`, a one-shot `journalJudged` or `addressesLabelled` is missed; the pump has no timer, so friend sends wait forever. Today wiring precedes `start()` (`CP:560-600` before `:617-624`). Mitigation: `attach` asserts the session has not started and never replays. Test: a wiring test that attach precedes start.
- **Dropped re-runs.** Constructor injection removes the pass re-runs the setters do. In the app all three are no-ops at wiring time: swap and handoff are guarded on account and E2E readiness (`S/box_sibling_swap.dart:117-125`, `S/box_friend_handoff.dart:547-555`), rotation on a ready box (`S/box_sibling_rotation.dart:103-107`). The one setter with an effect is `consumer=`, which drains (`S/box_session_wiring.dart:10-13`); `claim` keeps that drain. Test: a PR C1 characterization test counting drains from construction to first ready.
- **Listener order.** Once two modules listen to `ready`, the order "notify, kick pumps, catch-up tick, photo sync" (`M/box_friend_read.dart:573-580`) depends on subscription order. Test: the facade notification-order test plus one `BoxLink` ordering test.
- **Deadlock.** A `readsIdle` listener that awaits `drainInboxSettled()` waits on the chain it runs in (`S/box_session_wiring.dart:28-32`). Mitigation: listeners are `void`. Test: a drain requested from the idle handler completes.
- **Stale session after logout.** `clearAll` runs before `_unwireBox` (`CPb:160-168`); a forwarder still attached could deliver an offer from the disposed session, and the epoch check covers only the store path. Test: the facade "clearAll mid-read" test, plus `detach` cancelling before it returns.
- **Throwing listener.** With several listeners, one throw skips the rest; identical to today for a single listener. Test: a `BoxSignal` unit test.

## 9. Trade-offs
- **For:** `ConnectionProvider` stops knowing messaging method names; subscriptions outlive session replacement; phase 5 is two adapters.
- **Against:** a custom 20-line signal type instead of `Stream`; two indirections per event (session, then link); every event has one listener today except `firstContactsChanged`, so publish/subscribe buys little now; twelve of the 17 closures are queries that events cannot express, so this is really "events plus two ports"; PR C2 costs about 25 ledger entries.
- **Do not choose this if** the lead wants the smallest diff, or wants a wrong wiring to fail at compile time: an unsubscribed event is silent, a missing constructor argument is not.
- **What I would prefer:** plain constructor ports throughout (a `BoxReader` and a five-method `BoxListener` passed to `BoxSession`), with `BoxLink` kept only as the holder of the attached session.
# Row 15: the relayed message that crosses an account switch (repro)

**Written:** 2026-12-22 by the lead; run on 2026-12-21, app code `ca30e7a9`. The test file was throwaway and is deleted; this is all of it that differs from an existing file.

## Result

```
direct   finished=false  holder=null             shown=0
relayed  finished=true   holder=281474976710657  shown=1  (record: account 1's text, readable under account 7)
```

## Cause (the code BEFORE #388; line numbers of `ca30e7a9`)

`MessagingProvider._runDecryptSerialized` (`messaging_provider.dart:721-738`) reads `_boxSessionEpoch` when it is called. `_takeRelayed` (`messaging_provider.box_relay.dart:246`) calls it from INSIDE an own-account read. If the sign-out landed while that outer read was decrypting, the inner call picks up the new epoch and `_boxReadStale` (`box_store.dart:279`) answers "fresh". A sibling's copy of an accept nests the same way (`first_contact_receive.dart:222` -> `_openKept` -> `first_contact_accept.dart:168`), but the nested part only decrypts. Its outer part is unguarded: program §10 row 16.

**Fixed 2026-12-22, another way:** `_takeRelayed` refuses a stale read before it queues; the idea below was not taken. Zones follow every future a read starts, so one that drained the NEW session's inbox would stamp its reads as stale. No such path was found (`onHeldFramesReleased` drains the current session, but only from user taps); the local check has no such risk and also keeps the new account's contacts from judging the message.

## Fix idea (rejected)

A nested call inherits the epoch of the read it runs in: `Zone.current[_boxReadEpochKey] as int? ?? _boxSessionEpoch`. A user's accept runs in no read zone and keeps the current epoch.
- Check first: zones are inherited by every timer and future STARTED in a read. If anything started in an old read can later queue a NEW session's read, that read would be refused as stale. `BoxInbox.drain` expects to be called from inside a read (`box_inbox.dart:134`), and a read queued there runs in that zone. It is harmful only if an old read's work drains the NEW session's inbox: trace `connection_provider.dart:561`, `:651`, `:673` and the ack timer (`box_inbox.dart:329`) before choosing this. An alternative with no such risk: pass the outer epoch only at the nested call sites.
- The fix needs its own mutant where the epoch is taken: M04 and M05 only cover the check in `box_store.dart`.
- Before #388 only `_storeBoxMessage` and `_announceHeld` asked the guard; since #388 `_takeRelayed` asks it too.

## Test recipe

Copy `frontend/test/providers/messaging_provider_box_relay_test.dart`, then:
1. add `import 'dart:async';`;
2. give the fake a gate: `decrypt` becomes `async { final text = inbound; await hold?.future; return text; }`, with a field `Completer<void>? hold;`;
3. replace everything from `group('sending to a friend'` to the end with the code below. The real tests need `expect`s: relayed must end like direct.

```dart
  Future<void> run(String label, BoxInboxEntry e, ContactRecord? peer, String text) async {
    encryption.inbound = text;
    encryption.hold = Completer<void>();
    final done = provider.consumeBoxEntry(e, peer);
    await pump();
    provider.clearAll();
    encryption.clearAll();
    await encryption.store.initialize(7,
        checkServerIdentity: () async => const ServerIdentityGuard(exists: false));
    provider
      ..setCurrentUserId(7)
      ..onConnect(false);
    encryption.hold!.complete();
    final finished = await done;
    await pump();
    final id = await encryption.store.wireHolder((senderId: 2, wireId: _wire));
    print('RESULT $label finished=$finished holder=$id shown=${rowsOf(_wire).length} '
        'record=${id == null ? null : await encryption.store.getDecryptedContent(id)}');
  }
  test('direct', () => run('direct', entry(), _bob, bobSays('secret of account 1')));
  test('relayed', () => run('relayed', entry(peer: 1, device: 3, viaSelf: true), null,
      E2eEnvelope.buildRelay(user: 2, device: 1, envelope: bobSays('secret of account 1', ad: [3]))));
}
```

The account ids are 1 and 7 on purpose: device ids in that file are 1 to 3.

## Device drive (2026-12-22, staging web, bundle `pr388-42de8631`)

Setup: `r388a` on two linked web devices (A1 `:8303`, A2 `:8304`), friend `r388c` (`:8312`), switch account `r388d`. A2 ran under CPU throttling x6.
1. A2 closed. `r388c` became a friend and sent 15 texts. A1 showed all 15 once, in order; 16 frames waited on A2's self-queue (the 15 relays and the accept copy).
2. A2 opened, logged out while reading: 6 messages stored, 7 rows in the journal, 1 decrypted and not finished.
3. `r388d` signed in on A2: "Brak czatów", 0 message rows and 0 journal rows under its id; account A's 6 / 7 / 1 unchanged.

NOT shown: that this very read had passed its decrypt when the epoch moved (timing), the old build doing it wrong on a device (the unit tests show that), the relayed messages on A2's screen (only their stored rows), a phone. A's return on A2 stopped at the link gate, so the 7 rows were not seen finishing there.

Recipes:
- A friend may use the relay only after EVERY sibling sent its first `alive`: open the newly linked device a second time before closing it, or the friend's sends go red ("ma starszą wersję aplikacji").
- The relay window closes when the closed device next opens: it hands the friend its queue. Each run needs a fresh friend.
- Relays reach the queue some seconds after the friend's ticks: count `box_msgs` again before opening A2.

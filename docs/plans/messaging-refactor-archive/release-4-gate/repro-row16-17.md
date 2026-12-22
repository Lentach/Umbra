# Rows 16 and 17: a first-contact copy or a goodbye that crosses an account switch

**Written:** 2026-12-22 by the lead. PR #389, squash-merged as `a49a8b12`, not released. The rules are in `docs/architecture/messaging.md` §4; this file holds the evidence and the recipes.

## What was wrong
- `_takeFirstContactCopy` and `_takeGoodbye` took the link, the contacts and the user id AFTER the decrypt, so they answered for the account signed in then.
- Red before the fix (`messaging_provider_box_first_contact_test.dart`, group "a sibling copy still being read when another account signs in"): the new account got the friend, or the request, or lost its own request; a goodbye deleted its friend's record and one queue and called `onBoxFriendshipEnded`.

## Choices
- **A check at each await, not one at entry:** a switch can land in the list adoption, the kept request's decrypt, the own-photo upload, a contact write or a queue delete.
- **A goodbye destroys its own account's history first.** Checked only after the queue deletes, the old account's record could be gone and nothing would name that chat again.
- **`BoxSession` compares the store's owner, not `_disposed`.** A session that retires a revoked device outlives the logout undisposed, up to `kRetireWait` (15 s). A disposed session of the SAME account may finish its own ending.
- **`_takeHandoff` takes the owner before its first await.** Read after the contact write, it was already the new account. Without the check after `ensureInbound`, the hand-back carried account 1's name under account 7.

## Not fixed here (program §10)
- Row 18: the pin and the raw text inside the frozen encryption layer. So a switch inside the decrypt itself can still lose that frame.
- Rows 20 to 22: a crossed request, a friend's handoff, a person's own accept or unfriend, and what `ensureInbound`, `rotateInbound`, the handoff pass and `rekeyFriend` write after their network step. One cause: a session that outlives its store. It deserves one cure, not a check per method.

## Test traps met
- The fake's `decryptGate` waits BEFORE the real decrypt. After a switch that decrypt runs on the new account's sessions and throws, so the read never reaches the code under test. Set `plaintextOf` before opening the gate.
- A session test that disposes the session itself hides the undisposed case.
- A "nothing was sent" assertion is empty when the new account has no Signal session: log what the session asks to be SEALED (`encryptForFriend`) instead.

## Device drive (2026-12-22, staging web, bundle `pr389-891a9c82`)
A = `r389b` on two linked web devices (A1 `:8303`, A2 `:8304`), friend C = `r389c` (`:8312`), other account D = `r389d` on A2's browser. Password: `.planning/messaging-refactor/drive-388-accounts.json`.
1. Decline on A1: the request left A2. Crossing invites, and C invites / A1 accepts: friend on A1 and A2.
2. C removes A: chat and message rows gone on C, A1, A2; with A2 closed, gone at its next start.
3. The goodbye held at A2's socket, released together with the logout click under CPU x6, then D signed in with the same friend C: D's contact row and messages intact, both ways afterwards.

NOT shown: that the goodbye was being read at that instant (no journal row seen, so the logout probably came first); a copy of an accept or decline across a switch; a phone.

Recipes:
- **Hold a box frame:** an init script that wraps `WebSocket.prototype.addEventListener('message')` (the app does not use `onmessage`) and queues every frame from the first one that contains `/box` and `"msg"`, until released.
- **Read the 12 words from the screenshot.** They are not in the semantics tree, and "Kopiuj słowa" did not reach the page: the clipboard read gave this PC's own clipboard.
- **Secure account A BEFORE its second login**, or that login replaces the first device's identity.
- **After linking again on the same browser, remove the old device entry** (Ustawienia, Urządzenia), or the friend's sends go red ("ma starszą wersję aplikacji").
- Type into the composer, then send with a held tap on (377, 811); `Enter` right after typing sent nothing.

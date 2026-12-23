# Row 25, the last line of a chat in the list: drive and faults, 2026-12-23

Two release web builds on staging `:3100` (backend 0.2.136): the new one of `29ad5ef5` (code as in `54bdf235`), and master's of `06584875` (#402, merged since, touches no line of the chat list). Three clients, each its own Chrome profile: A on the new build, N and B on master's. B is a friend of both and writes. A and N stay on the chat list, B's chat not open, and take every step at the same time. Both also hold eight more chats, whose last messages are younger than the old ones in B's chat. No phone and no emulator.

Since `54bdf235` the app code of the branch has changed by #403 alone: how the phone's encrypted store writes to the disk. On the web its one new call, `SecureKv.flush`, answers at once and does nothing. So the drive holds for the merged head too.

## What the chat list says about B

| Step | New build (A) | Master's build (N) |
|---|---|---|
| B writes "one", "two", "three" | "three", first in the list | The same |
| "three" is deleted for everyone | "two", first in the list | The name alone; the row falls from place 1 to 9 |
| "two" is deleted for everyone | "one", first in the list | The name alone |
| "one" is deleted for everyone | The old text of 06:02 with its time; the row moves once, from 1 to 9 | The name alone |
| Two texts that disappear after a minute; the chat is opened and left, the minute runs out | The old text of 06:02 | The name alone |
| **The same, but no device can take the read receipt:** the switch is on in A and N, the server is frozen before they open the chat | After the minute the text is gone, the old one stands there | The text still stands there after the minute, with "disappears after reading", and also after the server is back |
| The chat is deleted on this device; one text comes and is deleted for everyone | Nothing under the name, which is right; no cleared text comes back | The same |
| One more text comes, is read and runs out | Nothing under the name, right | The same |

- The unread number does not move when an older text shows again. It does not go down either when unread texts are deleted for everyone: that is rows 32 and 34, both builds alike.
- Sound: the web app plays none for a message (`IncomingMessageSoundService`), so there was nothing to hear. In the code only a message that arrives asks for one.

## Does the row jump?

The page was read at every frame it drew (about 230 a second); each change of B's row, its place and its text, was noted.

| Messages in B's chat | New build | Master's build |
|---|---|---|
| About 40, three deletes | The new text in the same place; one move, at the end, when only an old text is left | Place 9 at once, no text |
| 3,000, four deletes | The same. In the two that were timed the page stood still for 39 ms at most | The same as above; 44 ms at most |

- In no frame of the new build was the row without a text. So on the web the store answers before the next picture, and the jump that the red test shows (`chat_rows_test.dart`) could not have been seen here. The code before that cure was not driven.

## Not driven: tests only

- Unfriend and friends again, and a chat deleted here that had a pinned message (`conversations_provider_test.dart`).
- A clear, a wipe, a sign-out, another account, a new message or a second delete while the store is read (`chat_rows_test.dart`).
- A last message that runs out in a chat that is just being cleared (`messaging_provider_box_last_message_test.dart`).
- Android: the changed code has no branch of its own there, but its store answers later than the web's.

## The faults

- LL01-LL31: all KILLED, the last 14 of them on `54bdf235`. LL32-LL36, the overseer's, were caught by no test at first; four new tests and one more line in a fifth catch them. The 120 older ones of the files the PR touches, on `d30f86d4`: 119 KILLED, CR99 as recorded.
- The full suite's result stands in the PR.

## Recipes

- **Old messages by the thousand, without sending them:** with the app closed (a page of the same origin that is not the app, `startBlank`), write plain rows into `localStorage`, each value the JSON of a JSON text:
  - `flutter.e2e_<uid>_decrypted_<local id>`: `{content, senderId, _cid, _savedAt, _createdAt, _wid, _wsid}`; `_cid` is 2^48 + the friend's id, the times are ms;
  - `flutter.e2e_<uid>_contact_v1_<user>`: `{v: 1, userId, username, tag, state: 'friend', box: {at}}` for a chat with somebody who does not exist;
  - then `flutter.e2e_<uid>_boxlid_v1` past the last id. The web store takes a plain row of a sealed family for an old one and seals it itself. 3,010 rows take 20 ms.
- **Where a row stands at every frame:** a `requestAnimationFrame` loop in the page that reads the `flt-semantics` nodes and notes each change. Pictures (`Page.startScreencast`) came once a second and can miss a jump.
- The blocks of one `gate-driver.mjs run` start together. Steps of one client belong into one block, or two of them tear at the same mouse (`'left' is already pressed`).

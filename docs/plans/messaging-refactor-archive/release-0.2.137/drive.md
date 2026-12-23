# Web 0.2.137: the release build as a whole, and the live version, 2026-12-23

What each repair does was driven with its own PR (`pr-row-25`, `pr-row-26`, `pr-row-47`, `pr-rows-32-34`). This is the version as it went out, all of them together.

## Before: the release build on the test server

Release web build of `f37ad5fd` (master `265d862c` and the version line) on staging `:3100`, 19:27 to 19:36. The old page is what was live then, 0.2.136 `838e1fca`: a copy of the published files.

| Step | Seen |
|---|---|
| An open page of 0.2.136 while the new version is put in its place | The open page goes on working and gets messages. Its next start is 0.2.137, still signed in, the chat and both unread messages are there |
| Two unread texts, one is deleted by its sender; a new start | 2, then 1; 1 |
| One removes the other; both start again, both named in the server's copies | Both stay without the other |
| Sign out, in as somebody else, and back | Each account has its own chats; texts both ways in both |
| Erase from Settings | The login form; the app's own one-line note is all that is left, also after a new start. A new sign-in, a new friend, texts both ways |
| Erase from the lock screen | The same; a new sign-in brings the contacts back from the server's copy |

Seen beside it, old and known (decision 124): a friend who had lost its storage as well, after that copy was written, could not be reached, nor reach us. Each writes into the other's dead queue.

## After: the live version, published 20:13

- The smoke script passed: `f37ad5fd` in the app that is sent, compressed and byte for byte the same unpacked, headers there. The server was not touched (0.2.136 `838e1fca`, no restart).
- Two throwaway accounts, signed in on 0.2.136 before the change, their pages open over it: the next start was 0.2.137, signed in, the chat there. A text each way; the unread number went from 2 to 1 when a text was deleted and stood at 1 after a new start; a removal held over a new start on both sides, both copies on the server written first. Both accounts were deleted through the app.
- Ten minutes later the server's log held these steps and nothing else.
- 20:42, staging, a window that is really hidden, 0.2.137 beside 0.2.136: `pr-rows-32-34/drive.md`.

## Not driven

A real phone, an iPhone, the app on a home screen, a second device of the same person.

## Recipes

- **The live version as an old page:** copy `frontend/build/web` of the main folder (its `version.json` names version and commit), replace the server's address in every file by the test server's, and look that the live one stands nowhere any more, or a throwaway account talks to the live server.
- **The copies on the server before a removal:** set `flutter.contact_backup_due_<uid>` in `localStorage` to `1` and start again; the key is gone once the upload went out.
- **The lock screen's erase:** passcode on, the padlock in the list, "Nie pamiętasz kodu?", the word it asks for.

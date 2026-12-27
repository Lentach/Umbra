# Android 0.2.153: moving to a new phone

Against the published 0.2.151: #520, #521, #523, #524, #525, and the message box of #529. Nothing under `frontend/android`, no new package. The server half (#519) is live since 2026-12-27 and works with 0.2.151 too. With an older server the page with the words says "yes" for any words.

**State of this page: what is in it. The tries of the finished file, both hashes and the way back are added when they are done.**

## What people get

| When | 0.2.151 | 0.2.153 |
|---|---|---|
| The app is closed or the connection breaks while the 12 words bring the account onto a new phone | The app opens and nothing written there ever goes out | The page with the words again; the same words finish the move |
| New words on a phone that lacks the key the account is locked with | Words are shown that open nothing | A sentence says why there are none now, no words |
| Words from before a start over | "Restore failed. Try again", for ever, and this phone's old texts are gone first | "You have no working words for this account", no field |
| A friend made, or removed, in the last hours before the move | Missing on the new phone, and the removed one is back | Right, when new words were made or the history file was saved before the move |
| A friend who comes only from the history file | Shows after a restart; no text passes | There at once, texts pass |
| Before the words are typed | Nothing about what they cost | "First save your message history" on the old phone, and what is erased or signed out |
| A reset runs and the words turn up | Both go on | The words end the reset, and the page says so |

## What it does not change

- Without new words and without the history file saved before the move, changes of the contacts from the last six hours can still be missing on the new phone.
- An account that was never locked: a friend's texts do not arrive on a new phone (#522).
- A text a friend writes after a start over and before accepting the new key does not arrive, and nobody is told (#452).
- The button on the page after a storage loss: #526. The way through Settings works.

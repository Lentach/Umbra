# Android 0.2.155: one account, one phone, moved with the 12 words

Against the published 0.2.153: #535 alone, and in it pages, words and the app lock during a move. Nothing under `frontend/android`, no new package, no change in the encryption files, the box or what is stored. The server stays as it is; that it refuses new links is #536, a step of its own.

## What people get

| When | 0.2.153 | 0.2.155 |
|---|---|---|
| Signing in on a new phone | "Link this device" with a code; the words behind a button | "Bring your account here", the field for the 12 words open at once |
| The same on an old phone that still has its messages | The same page | It says first that they go; the field opens after a tap |
| No words work for the account, for example after a start over | Said only while a reset ran | Said by itself, with the place to make new ones |
| Settings, Devices | A button to link a phone | No button; whether the account is locked with working words, and the way to lock it when it is not |
| A link code of an older app is scanned with the phone's camera | The page for it opens | Umbra opens and does nothing |

## What it does not change

- A second phone that is linked already stays. Once it signs out, only the 12 words or a reset bring it back, and both sign out the main phone.
- A phone with 0.2.153 or the web version can still show a link code; a phone with 0.2.155 can no longer accept one.
- An account that was never locked: a friend's texts do not arrive on a new phone (#522).
- Without new words and without a history file saved before the move, a friend made in the last six hours can be missing (#518, point 2).
- What a friend writes after a start over and before accepting the new key does not arrive (#452).

The tries of the finished file, the way back and both hashes follow in a pull request of documents.

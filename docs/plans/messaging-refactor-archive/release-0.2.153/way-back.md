# A way back from Android 0.2.153: the plain code of 0.2.151 as 0.2.154

Read, built and driven on 2026-12-28. The file is kept on the PC and published nowhere; it goes on a phone only on the owner's own word. Why a way back is a newer number, and why old code can destroy newer data: `../release-0.2.137/way-back.md`.

## Nothing has to be mixed in

Compared: `v0.2.151` with the merge commit of #533. `services/encryption/`, `encryption_service.dart`, `services/box/`, all of `frontend/android` and `pubspec.lock` are the same on both sides. 0.2.153 writes no new key and gives no stored row another shape.

| What 0.2.153 leaves on a phone | The old code | What a person sees |
|---|---|---|
| The mark "this restore is not finished" of a move that was cut off (#520) | Knows it: 0.2.151 sets and reads the same mark when an account keeps its keys (`markRestoreUnsettled`) | "Link this device" again; the same words finish the move |
| Contacts from a history file, without the old phone's queues (#524) | Reads them as after any restore | Nothing |
| A newer copy of the contacts on the server, sent with new words or a history file (#523) | Reads it like every copy | Nothing |

What comes back with it: the faults of a move that 0.2.153 cured (`android.md` beside this page).

## Driven

- **The signed file 0.2.154, Android 11, test server,** over 0.2.153 like any update (a higher number, nothing asked): two friends, one just removed, a text for a friend with new keys, a red text, one whose answer was lost, an edit, a heart and a pin that waited, one text sent while the app was closed. 15 rows, then 16 at the first start and the same 16 at the second, after 40 s in the background and a close by Android. None gone, none moved, the removed friend not back. The edit, the heart and the pin went by themselves, the red and the waiting text once each after a tap.
- **Forward again,** 0.2.153 over it (a lower number, which only a rooted emulator takes; people would get a newer one): 18 rows, none gone, nothing red or unreadable.
- **A move that was cut off, then the way back:** the app killed at the last step on 0.2.153, the old phone signed out already, then 0.2.154 over it. The old code shows "Link this device"; the same words finish the move after 0.7 s, the friend is there, texts both ways, after a restart too. 0.2.153 over it again: the same, no unreadable row.

Not driven: this file on a real phone.

## How it was built

A worktree on the tag `v0.2.151` itself, no commit of its own. As `release-apk.yml` does it, by hand on the PC, with `--build-name=0.2.154 --build-number=20154`, the commit's own time as `BUILD_TIME`, then `sign-ci-apk.ps1 -UnsignedApk`. Signer pinned, 16KB 18/18, `libapp.so` in all three `lib/` folders. 56,600,495 bytes, SHA256 `e6d7c0065335e9a72fc4b2615eeec3c0fe6d875cbef2fd72ab5c467d36efd706`. No public build stands behind it.

The number belongs to the file, used or not: the version after 0.2.153 is 0.2.155, for the web too.

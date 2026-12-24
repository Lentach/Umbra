# A way back from Android 0.2.140: the plain code of 0.2.137 as 0.2.141

Read, built and driven on 2026-12-24, before the tag of 0.2.140 (built and signed) and after it (driven). The file is kept on the PC and published nowhere; it goes on a phone only on the owner's own word. Why a way back is a newer number, and why old code can destroy newer data: `../release-0.2.137/way-back.md`.

## This time nothing had to be mixed in

All 31 files of `v0.2.137..4ba7a4d7` that belong to the app were read, twice, by two readers apart. On Android 0.2.140 writes nothing that 0.2.137 does not know:

| Looked at | Difference on Android |
|---|---|
| The message database: tables, fields, layout number, file name | none (one comment) |
| Secure storage, passcode, login | none: the question "is this a phone?" stands in one place now (`keepsSecretsInSecureStorage`) and answers as before |
| Preferences, box rows, message records | none |
| New files on the phone | none; `fp_installed` is written on an iPhone only |
| What friends and our other devices are sent | the same kinds; "we accepted" can go out later than before, when the box is there again |
| `android/` | `KeyboardInsetsFix.kt` and one line in `MainActivity.kt`; no permission, no manifest line, no plugin |

What comes back with it: the message box that hangs (#414), a second device that can miss a new friend (program §10 row 54), and up to 22 s of waiting after a break.

## Driven

Over 0.2.140 with its history, staging, Android 11: 32 rows → 33 at the first start (one written while the app was closed) → 35 at the second, after a text each way, 40 s in the background and a close by Android. None gone, the log clean, the linked browser still linked. Then 0.2.140 over it again (a rooted emulator allows the lower number): signed in as before.

Not driven: this file on a real phone.

## How it was built

The worktree stands on the tag `v0.2.137` itself, no commit of its own. As `release-apk.yml` does it, by hand: `patch_webcrypto_16k.ps1`, `flutter build apk --release --android-project-arg=umbraUnsignedRelease=true --build-name=0.2.141 --build-number=20141` with the four `--dart-define`s, then `sign-ci-apk.ps1 -UnsignedApk`. Signer pinned, 16KB 18/18, `libapp.so` in all three `lib/` folders. 56,240,047 bytes, SHA256 `acc3ebc15db971bcb64d4a95197d8cf77299eb788a9f00020c35b79bee79ccb8`. No public build stands behind it: the workflow refuses a tag that is not on master.

The number belongs to the file, used or not: the version after 0.2.140 is 0.2.142.

# A way back from Android 0.2.157: the plain code of 0.2.155 as 0.2.158

Built and driven on 2026-12-29. The file is kept on the PC and published nowhere; it goes on a phone only on the owner's own word. Why a way back is a newer number: `../release-0.2.137/way-back.md`.

## Nothing has to be mixed in

0.2.157 writes the two moments of the app lock where 0.2.155 looks for them, and beside each a second value that 0.2.155 does not read. Under `frontend/lib` only the app lock differs, under `frontend/android` only `MainActivity.kt`; `pubspec.lock` is the same.

## Driven

The signed file 0.2.158 on Android 11, test server, over the real 0.2.157 like any update, in a pause after five wrong codes: the pause went on (24 s left), the right code opened, 7 texts there, two more both ways, the friend still there. Not driven: this file on a real phone.

## How it was built

A worktree on the tag `v0.2.155`, no commit of its own, by hand on the PC as `release-apk.yml` does it, with `--build-name=0.2.158 --build-number=20158` and the commit's own time as `BUILD_TIME`, then `sign-ci-apk.ps1 -UnsignedApk`. 56,334,255 bytes, SHA256 `a82c23e3f08e58d9a26911f1a1c74a030987f9649e3e41f72aec083fa8234b55`. No public build stands behind it.

The number belongs to the file, used or not: the version after 0.2.157 is 0.2.159, for the web too.

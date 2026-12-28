# A way back from Android 0.2.155: the plain code of 0.2.153 as 0.2.156

Built and driven on 2026-12-28. The file is kept on the PC and published nowhere; it goes on a phone only on the owner's own word. Why a way back is a newer number: `../release-0.2.137/way-back.md`.

## Nothing has to be mixed in

`v0.2.153` against the merge commit of #535: 13 files under `frontend/lib` differ, all of them pages, texts and the flag that holds the app lock back during a move. `services/encryption/`, `encryption_service.dart`, `services/box/`, `frontend/android` and `pubspec.lock` are the same on both sides. 0.2.155 writes no new key and gives no stored row another shape.

What comes back with it: the page with a link code after signing in, and the button to link in Settings, Devices.

## Driven

The signed file 0.2.156 on Android 11, test server, over 0.2.155 like any update: two friends, one removed, 18 rows with photos and a voice note. None gone, none moved, texts both ways, also after a second start. Not driven: over a move that was cut off (0.2.153 itself finishes one, `../release-0.2.153/android.md`); this file on a real phone.

## How it was built

A worktree on the tag `v0.2.153`, no commit of its own, by hand on the PC as `release-apk.yml` does it, with `--build-name=0.2.156 --build-number=20156` and the commit's own time as `BUILD_TIME`, then `sign-ci-apk.ps1 -UnsignedApk`. 56,633,263 bytes, SHA256 `491697c5eeac42d4b90af38da636365e0bdaa42f5d0e80b127d69a1c687dddf2`. No public build stands behind it.

The number belongs to the file, used or not: the version after 0.2.155 is 0.2.157, for the web too.

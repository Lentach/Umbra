# A way back from Android 0.2.159: the plain code of 0.2.157 as 0.2.160

Built and driven on 2026-12-29. The file is kept on the PC and published nowhere; it goes on a phone only on the owner's own word. Why a way back is a newer number: `../release-0.2.137/way-back.md`.

## Nothing has to be mixed in

An attachment that is not on the box yet has an entry of its own shape (its address is `wait:<tempId>`), and its file lies in a folder 0.2.157 does not know. 0.2.157 passes over such an entry, deletes neither it nor the file, and sends nothing for it. `frontend/android` and `pubspec.lock` are the same on both sides.

What goes back with it: what did not go out is hidden, not lost. It is there again with the next version.

## Driven

The signed file 0.2.160 on Android 11, test server, over GitHub's own build of 0.2.159 like any update, with unsent ones on the phone: a photo that was uploaded, one that was not, a voice note, a text, and with another friend a photo that waits for his new device.

| | Shown | "Retry" |
|---|---|---|
| 0.2.160 | the uploaded photo and the text | each once at the friend, nothing empty; texts both ways |
| 0.2.159 again | the other photo and the voice note too; the waiting one still waits | each once; the waiting one after its tap |

28 rows with two friends at the end, none gone. The encrypted file of the photo that 0.2.160 sent stays until its end (60 days) or a sign-out. Not driven: this file on a real phone.

## How it was built

A worktree on the tag `v0.2.157`, no commit of its own, by hand on the PC as `release-apk.yml` does it, with `--build-name=0.2.160 --build-number=20160` and the commit's own time as `BUILD_TIME`, then `sign-ci-apk.ps1 -UnsignedApk`. 56,342,447 bytes, SHA256 `b8559c83cd740ebd33e8788b889823c624e459bcf572706c2e857718c0d196ac`. No public build stands behind it.

The number belongs to the file, used or not: the version after 0.2.159 is 0.2.161, for the web too.

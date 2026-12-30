# A way back from Android 0.2.161: the plain code of 0.2.159 as 0.2.162

Built and driven on 2026-12-30. The file is kept on the PC and published nowhere; it goes on a phone only on the owner's own word. Why a way back is a newer number: `../release-0.2.137/way-back.md`.

## Nothing has to be mixed in

0.2.161 stores nothing new. A received message with a timer that nobody opened has no end time in its record, where 0.2.159 wrote one day after the send. 0.2.159 reads such a record, does not show the message once it is a day old, and by reading does not destroy it before its 30 days.

What goes back with it: unopened messages older than a day are hidden, not lost. They are there again with the next version.

## Driven

The signed file 0.2.162 on Android 11, test server, over GitHub's own build of 0.2.161 like any update, with a text, a photo and a voice note, unopened and a day old, in the chat. The list of 0.2.162 showed nothing of them; its chat was not opened. 0.2.161 again: all three there, no other row gone, texts both ways. Not driven: this file on a real phone.

## How it was built

A worktree on the tag `v0.2.159`, no commit of its own, by hand on the PC as `release-apk.yml` does it, with `--build-name=0.2.162 --build-number=20162` and the commit's own time as `BUILD_TIME`, then `sign-ci-apk.ps1 -UnsignedApk`. 56,354,735 bytes, SHA256 `5c3b15dfeec83e69cd4352dcdf594216c05dba07f3058d87953479764e421903`. No public build stands behind it.

The number belongs to the file, used or not: the version after 0.2.161 is 0.2.163, for the web too.

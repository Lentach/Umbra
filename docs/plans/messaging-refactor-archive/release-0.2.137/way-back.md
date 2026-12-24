# A way back from Android 0.2.137: only forward, with the old code under a higher number

Read, built and driven on 2026-12-23. The file is kept on the PC and published nowhere; it goes on a phone only on the owner's own word.

## Why it cannot be plain 0.2.132

- Android refuses a lower `versionCode`, and an uninstall destroys the keys and the history. So "back" means the code of 0.2.132 as 0.2.138 (20138).
- **On a phone whose message database has a damaged page the old code would destroy every stored message,** about 20 seconds after the start or when the app goes to the background. Its key change takes "the rows could not be read" for "no rows are left" and deletes the old keys. #397 cured that. The loss shows only at the next start.
- So the way back is `v0.2.132` plus the phone's store as it is on master, six files of #397, #401 and #403, taken whole: `content_db.dart`, `record_db.dart`, `native_content_store.dart`, `content_key_manager.dart` (all `services/encryption/`), `services/secure_kv.dart`, `MainActivity.kt`. They were byte-identical between the tag and the parent of #397, so they fit without a change.

## What the old code does with data of the new one (by reading, both sides opened)

| What is new in the data | The old code |
|---|---|
| Store: schema version, tables, file name, record fields | The same on both sides: no migration, nothing to refuse |
| Several content keys alive, a key change cut off half way | Loads every key and finishes the change |
| `boxlook_v1` holds a second map, who was taken out here (#408) | Ignores it, and drops it at its next write of that row. Somebody removed in the last hours can be back once; removing them again is enough. Nobody disappears |
| `boxin_v1` rows with `seen` (#409) | Reads them as ordinary rows: the message comes once. Only the unread number can be off until the chat is opened |
| An unsent message, a message stored just before the app was killed | Not sent twice: it finds the stored copy by its wire id |
| A pending device key (#384) | Never promotes it, so linking and removing devices can be refused until a newer version runs. Messages are not affected |

What comes back with it: every bug cured since 0.2.132 except the three of the store.

## Driven

- Over 0.2.137 (`d2aefb6f`), live server, three seconds after a deletion and with a friend removed just before: 16 rows at the first start and at the second, 40 s later; the deleted one gone; the removed friend back once, as read; the unsent message went out once.
- Over the final code (`265d862c`), staging, with two friends whose new keys waited, one confirmed before the switch and one after it: each waiting text exactly once, at both starts.
- On a Samsung (arm64), staging, six seconds after a deletion: every row except the deleted one, plus the text sent meanwhile. Then later starts, each after 40 s in the background, counted at the fourth: the same rows.
- Not driven: a damaged page under this very file (the tests and the drive of #397 only).

## How it is built and given out

- A branch from the tag with the six files. Then what `release-apk.yml` runs, by hand: `patch_webcrypto_16k.ps1`, `flutter build apk --release --android-project-arg=umbraUnsignedRelease=true --build-name=0.2.138 --build-number=20138` with its four `--dart-define`s; then `sign-ci-apk.ps1 -UnsignedApk`. The workflow itself refuses a tag that is not on master, so no public build stands behind the file: the record has to say so.
- **Look for `libapp.so` in all three `lib/` folders before you call it a release file.** The first one had it for the emulator only (`--target-platform`): it installs on every phone and dies at the start.
- The number belongs to the file, used or not: the version after 0.2.137 is 0.2.139 (the web has it since 2026-12-24).

## For the next release

Repeat the reading, not the result. Compare the tag that is out with the new commit: the database file, secure storage, the box rows, the message records, preferences, `android/`. A new name or field on one side only is a row of the table; "moved" is not "changed". Then drive it: two starts of the old code with 20 seconds and one trip to the background between them.

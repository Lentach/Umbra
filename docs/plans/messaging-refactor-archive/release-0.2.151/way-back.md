# A way back from Android 0.2.151: the plain code of 0.2.145 as 0.2.152

Read, built and driven on 2026-12-26. The file is kept on the PC and published nowhere; it goes on a phone only on the owner's own word. Why a way back is a newer number, and why old code can destroy newer data: `../release-0.2.137/way-back.md`.

## Nothing has to be mixed in

Two readers, each alone, compared `v0.2.145` with `ef14677e` at the exact commits, one what lies on the phone, one the records of the messages. `services/encryption/`, `encryption_service.dart`, `secure_kv.dart`, `auth_token_store.dart`, `local_data_eraser.dart`, all of `frontend/android` and `pubspec.lock` are the same on both sides; the store's layout number is 1. The sign-in and the erase were changed (#490), not the shape of what they write.

| What is new in the data | The old code | What a person sees |
|---|---|---|
| **An edit, a pin or a reaction that waits** (`boxunsent_v1_act_…`, #368) | Never takes it for a message, never sends it, keeps it up to 30 days | The own phone shows it as done, the friend does not have it. It goes out when a newer version comes |
| Unsent messages: `ta` (tried), `ra` (turned red) | Ignores both, keeps the wire id | Once at the friend. No hint that the friend may have it |
| `boxsync_v1` moved into the encrypted store | Does not find it and asks no other device for what was missed, as 0.2.145 does anyway | With a second device a gap can stay |
| `reactedAt`, `box.offered`, `over` in `boxlook_v1` | Ignored, dropped at the next write of that row | A late older reaction can win; somebody removed can be back once |
| A friend's new invitation that waits for their goodbye | Finished unread | They have to invite again |
| A text held for a friend who started over under a new device number (#431) | Played: it went to the new device, once, after the tap | |

What comes back with it: chats lost after "I forgot the code" and a sign-in without closing the app (#488), and every other fault cured since 0.2.145.

**For the version after a way back:** the `boxsync_v1` stamp is old then. It asks a second device for everything since, up to 30 days, and messages deleted only on this phone can return. Raise its `v`, and decide what to do with old waiting reactions.

## Driven

- **The code, test server, Android 11,** over 0.2.151 with two friends, one just removed, a text whose answer was lost, a red one, an edit, a heart and a pin that waited, a text for a friend with new keys: 16 rows → 17 at the first start (one written meanwhile) → the same 17 at the second, after 40 s in the background and a close by Android. None gone, none moved, the removed friend not back. The red one and the waiting one went once. Then 0.2.151 over it again: the edit, the heart and the pin were at the friend within 1.1 s.
- **The signed file, live server, Android 11,** over the signed 0.2.151: 22 rows → 23 → 23, none gone, a text each way.

Not driven: this file on a real phone.

## How it was built

The worktree stands on the tag `v0.2.145` itself, no commit of its own. As `release-apk.yml` does it, by hand, with `--build-name=0.2.152 --build-number=20152` and the four `--dart-define`s, then `sign-ci-apk.ps1 -UnsignedApk`. Signer pinned, 16KB 18/18, `libapp.so` in all three `lib/` folders. 56,264,623 bytes, SHA256 `289332e780142cd68c630aaee6defcb4fca1e1c2a410db2afcc5181275a103b2`. No public build stands behind it.

The number belongs to the file, used or not: the version after 0.2.151 is 0.2.153, for the web too.

# Row 47, a removed person stays removed after a restart: drive and faults, 2026-12-23

Release web builds on staging `:3100` (backend 0.2.136): first master's of `787de5bf` in both clients, then the new one of `f55bbf22` in both, with the same accounts. The code became a little simpler after that (`7192c108`, the same behaviour): the removal on both sides, the upload that fell due and "friends again" were driven once more on it, with the same results, and the Android app was built from it. D and B are the two people; A is a third one who invites D. Each has its own Chrome profile.

Before each case the server's copy of the contacts held the other person, on both sides, written by the app itself. "Starts again" always means: before the owed upload went out.

## What stands in the contacts after the start

| Step | Master's build | New build |
|---|---|---|
| D removes B; D starts again | B is a contact again. D's text to B shows one tick and never arrives; B's new invitation is not shown | B stays away, also one start later |
| B read the goodbye; B starts again | D is a contact again, the same way | D stays away |
| Both start again | Each has the other back, NOT connected: no text arrives either way. To get out both must remove each other once more | Nobody comes back |
| D blocks B; both start again | The block holds. B has D as a contact | Not driven again: a block keeps its record, only B's side was wrong, and that is the row above |
| D unblocks B; D starts again | B is a contact again; when the copy knew the block, B is BLOCKED again | B stays away and is on no list |
| D declines A's invitation; D starts again | The invitation stands there again | It stays away |
| The upload fell due while D was closed; D starts | B comes back, nothing is uploaded | B stays away. ONE upload at this start, then none is owed; B stays away at the next start too |
| D removes A, signs out and in again, starts once more | Not driven | A stays away. The due time stands where it stood |
| D loses its storage and signs in, the copy still names A, removed a minute before | Everybody the copy names comes back | The same: everybody, A too. Right: a store that was lost knows of no removal |

- **People who came back on master's build stayed** when the new build started on their store, until they were removed again. The table's first three rows were driven after that.
- **Nothing is uploaded at once.** After a removal the page sent the goodbye and the queue's delete, nothing to the backup. The due time stood where it stood, to the millisecond, over two short starts of D (277 minutes away) and one of B (168).
- **A goodbye that has to wait counts from when it is read.** D had lost its storage and so had a new key; B kept D as a contact, with the line that D writes from a new device, until B tapped it. Then the goodbye was read, D went, and stayed away over two starts.
- **They can be friends again.** B, removed, invites D: the invitation shows, D accepts, a text arrives each way. D invites A, whose own invitation it had declined: friends at once.

## Android 16, emulator, debug build of `7192c108`, B on the web

| Step on the phone | Seen |
|---|---|
| It removes B and starts again, twice | B stays away. The due time (88 minutes away) stands to the millisecond |
| B invites it again | The invitation shows; friends, a text each way |
| B removes it; it reads the goodbye and starts again, twice | B stays away |
| It unblocks B, whose block the copy held, and starts again, twice | B stays away and is on no list |
| Its storage is cleared, it signs in; the copy still names B, who had removed it | B is a contact again: a lost store is restored whole |

Master's build was not driven on Android; the code is the same on both platforms.

## Not driven: tests only

- A second device of the same person whose older copy is written after ours; a friendship made again there: `contact_backup_service_test.dart`, `contact_store_test.dart`.
- An upload that failed, a restore the disk refused, a full disk, a kill between the two writes, two tabs, a newer build's row: the same two files.
- A queue the box did not delete, on both ends of a friendship: `messaging_provider_box_first_contact_test.dart`, `friends_provider_test.dart`.
- Requests that run out or are thrown out by the cap: `box_first_contact_test.dart`, `messaging_provider_box_first_contact_test.dart`.

## The faults

- RS01-RS47 and the fourteen older ones of the files it touches, 61, on `7192c108`: all KILLED. Since then only documents and master's #406 came in, which touches none of these files.
- The overseer's own, 30 on `f55bbf22` and 8 on `7192c108`: three holes in the tests, closed by RS44-RS47; two harmless.

## Recipes

- **A person INTO the server's copy:** set `flutter.contact_backup_due_<uid>` to `1` while the app runs, reload, wait five seconds; `rev` of the row in `contact_backups` has gone up. The app never lowers a noted time.
- **"Before the upload" needs no hurry:** the random time is hours away; look at it in the same key.
- After `Storage.clearDataForOrigin` the page must be loaded again before the login form is there.

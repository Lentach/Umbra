# Web 0.2.149: the release build, and the live version, 2026-12-26

What changes for a person on the web (#478, for #476 and point 1 of #461):

- **After somebody was removed, "Zaproszenia" no longer shows them with a button nobody searched for.** An invitation sent from it could never be accepted: the answer of the first search had used up its one-time key.
- **"Zaproszenia" opens empty,** without the answer of the last visit.
- **An invitation that did not go out can be sent again with the same button:** the server is asked for that person anew.

## Before: the finished build, 04:18 to 04:52

The one build of `ba4f389b` (#480). The old page is the finished 0.2.148, `ea704ac8`. Two files of the app differ from it, `friends_provider.dart` and `invitations_screen.dart`; nothing of the lock, the documents, the push or the page's own files. So the tries are cut to what those two can touch. Server and devices as at 0.2.147 (`../release-0.2.147/`).

| Step | Seen on 0.2.149 | On 0.2.148 |
|---|---|---|
| Removed, "Zaproszenia" opened, nothing searched | Nobody stands there, no button | They stand there with "Wyślij zaproszenie" |
| A name nobody has, left, opened again | Empty | "Nie znaleziono użytkownika" is still there |
| **The server gives no answer to an invitation** (its table of messages held for 40 s): "Nie udało się wysłać zaproszenia" after 20 s, then the same button again | The invitation is good, they are friends, a text each way; a second one-time key was taken for it | They never become friends |
| The line cut 60 ms after the tap | It had arrived; friends | |
| Removed, searched again, invited, accepted, three times | Friends each time, a fresh one-time key each time | The same |
| The four searches of #458 | Right | |
| A history of 0.2.148 (19 rows), the new version over it, back, forward again | 19, 22, 25 rows on each of three devices, none gone, none new; everybody hears everybody within 0.1 s | |
| A break of 20 s, twice | The friend's text 2.2 and 5.9 s after the line is back | |
| **`scripts/situations`, all five, on the finished files** | 65 of 65 | |
| Removal: a friend with a new phone; 0.2.148 beside 0.2.149 and two devices | 9 of 9; 19 of 19 | |
| Invite, accept, a text each way, the timer on and off, remove, invite again, on three devices; and the other one invites | Right on all three | |
| **"… zaakceptował(a) zaproszenie", the inviter started anew between the invitation and the acceptance** (a picture every 330 ms) | The line comes about 0.1 s after the press of the friend is through and stands for 2.3 s; the first tap on it opens the chat | The same line, for the same time |
| WebKit 26.5, 0.2.148 and 0.2.149 over it | 22 of 22 | |
| The red texts of the breaks tapped once; at the end, all of it | Each once on all three; 32 rows on each, none twice, none unsent, nothing left on the server | |

## After: the live version

Published on 26 December, 05:23:49 to 05:24:07, with `deploy-web.ps1 -SkipBuild`, right after the saved live folder (100 files) had been compared with the live one. The smoke check passed, `main.dart.js` as served is the finished one, all 66 files fetched from outside are the build's, the containers were not touched (server 0.2.145, `166b4add`). The way back: `~/web-rollback-ea704ac8`.

## Not driven

A phone, an iPhone, a real push. Documents, a hidden page and the app lock on this build (nothing of theirs changed; `../release-0.2.148/`). Behind the sign-in page of the live version.

## Besides

**Older and small, seen on the way:** for some seconds after "Nie udało się wysłać zaproszenia" the person still stands under "Wysłane" with "Czeka na odpowiedź" (#461).

**For the next drive:** the server gives five one-time keys per device and hour to searches (`SEARCH_OTP_BUDGET`); after that an answer has none, and an invitation works all the same. Whoever counts keys needs fresh accounts.

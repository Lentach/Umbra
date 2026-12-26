# Web 0.2.148: the release build as a whole, and the live version, 2026-12-26

What changes for a person on the web:

- **Whoever you remove finds out also when they have just set the app up on a new phone, and nobody is a friend again without an accept** (#381; #463, #469). Before, that phone went on listing you, and what they wrote to you vanished without a word. **Still open:** somebody who changes phones after the removal, or is away for more than 30 days; and it takes the new version on the side of the one who removes (Android has it with its next version). Only when something under a key not confirmed is held for that friend, the server sees one search of their name right after the removal (row 173).
- **An edit keeps its words and a reply its quote when the line drops** (#471). An edit also survives a look into another chat; a reply does not. Only in memory: a reload ends both.

A friend who still has an older version keeps the older version's behaviour on their side.

## Before: the finished build, 02:20 to 03:01

The one build of `ea704ac8` (#475). Driven was a copy that differs in one string, the server's address; the kit and the removal ran on the finished files themselves. The old page is the finished 0.2.147, `4e826efe`. Server and devices as at 0.2.147 (`../release-0.2.147/`).

| Step | Seen |
|---|---|
| **`scripts/situations`, all five** | 65 of 65 |
| **The friend set the app up anew, and we remove them without having confirmed the new keys** | They find out within 30 s, and after a new start of both; the next invitation is shown; nobody is a friend before the accept (watched for 75 s), nor after another start. 9 of 9 |
| **0.2.147 beside 0.2.148, both ways, and an account with two devices:** removed, told, invited again, nobody a friend before the accept, texts after it | 19 of 19 |
| **Our second device was closed at the removal and opens later**, the friend invited anew or not | The friend does not come back on either device before an accept; after it they are on both, and both write. 13 of 13 |
| **Somebody blocked on 0.2.147, then the new version** | Still blocked, their invitation shows nothing, also after another start; unblocked, they are friends again. 6 of 6 |
| The same step by step on three devices, with the timer on and off between | Contact, nothing, contact again on all three; texts each way; the timed text gone on both sides |
| A history of 0.2.147 (19 rows), the new version over it, back, forward again | 19, 22, 25 rows on each device, none gone, none new; everybody hears everybody within 0.1 s |
| A break of 20 s: twice with three chains of tries on the computer, four times with nothing else running | The friend's text 12.5 and 4.5 s after the line is back; then 5.8, 3.1, 3.1, 3.1 s. The part that reconnects is the same file as in 0.2.147 |
| The red texts tapped once; the first tap on a new friend's line | Each once on all three; the new chat opens |
| Two text files and two PDFs, both ways | 8 of 8 byte for byte, each once |
| A really hidden page; a muted chat | One card, then "2 new messages"; no card |
| The server away while a device with a passcode starts, on both versions | It asks for the code, a wrong one opens nothing, the chats are there once the server is back |
| At the end, all of it | 37 rows on each of the three, none twice, none unsent |
| **An edit half done:** another chat and back; the line gone for 12 s; sent without a line | The changed words stand there each time; the friend gets them once; the own half sentence is back after it. On 0.2.147 the words are gone in all three |
| **A reply half written, the line gone for 12 s** | The quote and the typed answer stand there, the friend gets the answer with the quote. On 0.2.147 the quote is gone and the friend gets a bare answer |
| The repairs of 0.2.147 once more | 34 of 34 |
| WebKit 26.5, 0.2.147 and 0.2.148 over it, with the app lock | 22 of 22 |

On an Android 16 emulator the same removals ran before the merge, on the branch: 11 of 11.

**An older fault found on the way (#476):** after a removal the page "Zaproszenia" shows the answer of the last search again, with a button that works; an invitation sent from it can never be accepted. The same on 0.2.147. Searched for again it is right, 3 of 3.

## After: the live version

Published on 26 December, 03:04:49 to 03:05:07, the same way as 0.2.147. The smoke check passed, `main.dart.js` as served is the finished one, all 66 files fetched from outside are the build's, the containers were not touched (server 0.2.145, `166b4add`). The way back: `~/web-rollback-4e826efe`; going back is safe after a removal, 0.2.147 passes over the two names that are new in a contact's record.

## Not driven

An iPhone, a phone with this build, a real push. A friend on Android 0.2.145 (the same rules as 0.2.147, which stood beside it). Behind the sign-in page of the live version.

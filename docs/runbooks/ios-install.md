# iPhone install runbook (free Apple ID, Windows PC, no Mac)

How the native iPhone app gets onto ONE iPhone of ours and stays there. Nothing is published: no App Store, no
TestFlight, no push. Everybody else on an iPhone uses the web app, as before.

**This file is public.** Never write an Apple ID, team number, device number, phone name or a line of xtool's output
into it, an issue or a commit. xtool prints the phone's name and number and puts the team number into the app's ID.

| Step | State |
|---|---|
| Build on a GitHub Mac, sign and install from Windows, first start | done on an iPhone 14, iOS 27.3.1, 2026-12-24 |
| Install again over the old app (the 7 days) | done 2026-12-30, after six days: 7 new days, the app opened with its passcode. With a login and chats in it: NOT tried, §5 |
| Over Wi-Fi instead of the cable | not tried |

## 1. What a free Apple ID allows

- An app stops opening **7 days** after it was signed. Installed again in time, it goes on.
- 3 such apps on a phone, 10 new app IDs in 7 days, own phones only, no push.
- Use a separate Apple ID whose loss would not hurt: xtool signs in the way Xcode does, through interfaces that Apple
  has not published, and Apple can lock such an account or bar it from signing.

## 2. The app file

- `.github/workflows/ios-build.yml` builds it **unsigned** on a GitHub Mac. What asks for a Mac: `docs/agents/testing-and-ci.md`.
- **Only a file from a commit whose iPhone build AND simulator tests are green goes on a phone.**
- Fetch it and compare its checksum with the `.sha256` beside it:
  `gh run download <run id> --repo Lentach/Umbra --name umbra-unsigned-ipa --dir <folder>`
- GitHub keeps the file for **14 days**. Keep the one that is on the phone: every renewal needs it.

## 3. The PC, once

1. **"Apple Devices"** from the Microsoft Store. Never open iTunes beside it. Unlock the iPhone, plug it in, "Trust".
2. **A Linux box of its own** in WSL (Ubuntu 24.04) with `socat`, `python3` and [xtool](https://github.com/xtool-org/xtool)
   1.26.0. `wsl --terminate <box>` ends only this one; never `wsl --shutdown`, it stops Docker for everybody.
   **`wsl --unregister` destroys the login.**
3. **The cable relay.** Linux reaches the phone through Apple's own service on Windows, port 27015. A small Windows
   `node` program joins its input and output to that port, and `socat` in Linux starts one per connection:

   ```js
   // usb-relay.mjs
   import net from 'node:net';
   const socket = net.connect(27015, '127.0.0.1');
   socket.on('error', () => process.exit(1));
   socket.on('close', () => process.exit(0));
   process.stdin.pipe(socket);
   socket.pipe(process.stdout);
   ```

   ```bash
   # in Linux; usb-relay.sh does: exec "/mnt/c/Program Files/nodejs/node.exe" C:/…/usb-relay.mjs
   socat TCP-LISTEN:27015,bind=127.0.0.1,fork,reuseaddr EXEC:/home/<user>/usb-relay.sh
   ```

   Handing the USB device itself to Linux (`usbipd`) is reported to hang during the installation; not tried here.

## 4. The Apple login, once

1. **First sign in at developer.apple.com/register and accept the Apple Developer Agreement** (free, not the paid
   program). Without it xtool says "No development teams found", but only after password and code are used up.
2. `xtool auth login --mode password`. The owner of the Apple ID types address, password and code themselves, in a window
   nobody else reads.
3. For the login and for every installation xtool also needs a helper server; how ours is set up stands in the private
   notes (`designs/ios-login.md`).

**What is kept, and must never be deleted:** `~/.config/xtool` in the Linux box (the login and the signing key). It is as
secret as a password. Two ways to lose it without meaning to, read in the source of 1.26.0:
- **a newer xtool.** Another version can drop the login by itself. Do not update while the login is needed;
- `xtool auth logout`, or removing the Linux box.

## 5. Install, and install again before the 7 days are over

The same steps both times. Choose a fixed day, two days before the end, so that one is left when something fails.

1. The phone's owner says yes to this app, today. The iPhone is unlocked, **the app is closed on it** (xtool hangs
   otherwise), "Apple Devices" is open.
2. Start the relay (§3.3) and the helper server (private notes).
3. In the Linux box:

   ```bash
   XTL_OMNISETTE_URL=<helper server, private notes> USBMUXD_SOCKET_ADDRESS=127.0.0.1:27015 \
     xtool install --usb <app>.ipa </dev/null
   ```

   It took 11 to 16 seconds, and the phone needs contact all that time: with a loose plug, hold it in place by hand.
   **Only "Successfully installed!" counts:** xtool also ends with 0 when it gave up. The empty input is on purpose:
   xtool then stops where it would otherwise ask whether to revoke a certificate.
   When the new 7 days end, `xtool ds profiles list` says (it prints the team and the phone too: never into a log).
4. The first time only: Settings > Privacy & Security > Developer Mode, at the very bottom (the iPhone restarts), then
   Settings > General > VPN & Device Management > trust the developer. **"Delete App" on that page removes the app with its keys and chats.**
5. Open the app: still signed in, chats there?

**Never delete the app to "install it cleanly".** Its keys and history go with it, and nobody can bring them back. An app
that has run out still has them (reported for such apps, not tried with Umbra): install over it.

What is known about the second time:

| Question | Answer | How we know |
|---|---|---|
| Is a new login needed? | No: Apple took the kept one after six days. It is dated one year ahead | seen, 2026-12-30 |
| A new certificate? | No: the same one, and no question about revoking. It runs one year, and xtool uses it again while Apple still lists it | seen, 2026-12-30; xtool's source |
| Where do the new 7 days come from? | xtool deletes the old permission at Apple and asks for a new one at every installation | xtool's source; Apple's list named new dates for both apps, 2026-12-30 |
| Must the developer be trusted again? | No, the renewed test app opened at once | seen, 2026-12-30 |
| Does the app keep its ID? | Yes, with the same Apple ID: `XTL-<team>.` and the app's own ID. **Another Apple ID gives a second, empty app beside the old one** | xtool's source; the renewed app still had its own data, 2026-12-30 |
| Does Apple sign the same app twice? | Yes: the first round was signed and packed when the cable dropped, the second signed anew and installed | seen, two minutes apart |
| Do login and chats survive? | They should: same ID, same team means an update. The passcode (Keychain) and the chosen colours (preferences) did. Other tools [report it for the rest](https://sideloadly.org/help/app-limits/) | passcode and colours seen, 2026-12-30; **a login and chats not tried**, nobody was signed in |

Try it with an empty test app first when something about the way has changed (another xtool, iOS or helper server).

## 6. When it does not work

| What you see | What it is | What to do |
|---|---|---|
| `noDevice`, the phone comes and goes | a loose plug; it holds for minutes and drops when data flows | the same command again, no new login; another cable |
| Windows shows the phone, xtool does not see it | Apple's service lost it seconds after it was plugged in | unlock the phone, plug it out and in again. Starting "Apple Devices" anew did not help |
| No word after "Installing", for minutes | the plug slipped at the last step; xtool waits on and names no error | end it in the Linux box (`pkill -f 'xtool install'`), plug in again, the same command. Seen once, 2026-12-30: the next try went through |
| `opTimeout` at "Connecting" | not seen here; [others have it](https://github.com/xtool-org/xtool/issues/308) | unlock the phone, close the app, once more; then stop |
| "The following certificates must be revoked", "Cancelled." | the signing key here and Apple's list do not fit any more | **stop, revoke nothing**; it can end every app signed with it |
| "Please log in" | the kept login is gone or refused | stop; a new sign-in is the account owner's decision |
| `-22410`, `-29004` | the helper's side of the login | stop, private notes |
| `0xe8008018`, `0xe8008024` | Apple has stopped this account from signing | **stop completely**: no other tool, no second account |
| The app does not open, "no longer available" | the 7 days are over, or Developer Mode is off | install over it, never delete it |

A crash report (Settings > Privacy & Security > Analytics & Improvements > Analytics Data > "Runner…") holds the team
number: never attach it to a public issue.

## 7. What is different on the iPhone when you test

- The passcode asks after **more than a minute** away: wait two minutes. After closing the app for good it asks at every new start, however short the absence was (since 0.2.157, `frontend/docs/passcode-lock.md`).
- Not tried on a real iPhone: a restart of the phone, an update over an app with a login and chats, "erase everything", a second device, a power cut.

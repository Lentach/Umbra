# Drive kit: how the 2026-12-16 device drives were scripted

How the baseline run (`docs/architecture/messaging-baseline-0.2.128.md`) and the F1/F2 fix drives (`baseline-f1-f2/findings.md`) were driven by an agent: a release web build in headless Chromium plus the Samsung over adb, both against the local staging stack. The handbook §5 says WHAT to set up; this file says HOW it was scripted, so a later session does not rebuild the scaffold from nothing.

**No secrets here, by rule** (the repo is public): keys appear as variable names only. Device PINs and account passwords come from the owner in the session, and are never written into a tracked file.

## 1. Backend: the staging stack (port 3100)
- Make a throwaway VAPID pair once, kept in gitignored `.planning/`:
  `cd backend && node -e "const k=require('web-push').generateVAPIDKeys(); require('fs').writeFileSync('../.planning/vapid-staging.json', JSON.stringify(k))"`
- Start it with that pair and the staging origins:
  `export WEB_PUSH_VAPID_PUBLIC_KEY=… WEB_PUSH_VAPID_PRIVATE_KEY=… ALLOWED_ORIGINS=$(grep '^ALLOWED_ORIGINS=' .env.staging | cut -d= -f2-)`, then `powershell -File staging.ps1 up`.
  - Containers: `fireplace-staging-backend-1`, `fireplace-staging-db-1`.
  - Check: `curl localhost:3100/version`.
- **"Frame delivered, answer lost" on demand:** `docker pause fireplace-staging-backend-1` during a send, wait past the 15 s answer timeout, then `docker unpause …`. Blocking URLs over CDP does not cut websockets (traps.md).

## 2. Web: release build served locally
- Build (PowerShell, so `deploy-web.config.ps1` can be dot-sourced for `$GiphyApiKey`):
  ```powershell
  . .\deploy-web.config.ps1
  $v = Get-Content .planning\vapid-staging.json | ConvertFrom-Json
  Set-Location frontend
  flutter build web --release --no-web-resources-cdn "--dart-define=BASE_URL=http://127.0.0.1:3100" `
    "--dart-define=GIT_COMMIT=<label>" "--dart-define=BUILD_TIME=<utc>" `
    "--dart-define=WEB_PUSH_VAPID_PUBLIC_KEY=$($v.publicKey)" "--dart-define=GIPHY_API_KEY=$GiphyApiKey"
  ```
  - `--no-web-resources-cdn`: headless Chromium has no TLS to the CanvasKit CDN (traps.md).
- Serve it as a supervised service: `cd frontend/build/web && python -m http.server 8301 --bind 127.0.0.1`. A second account C used a second origin (`:8302`) instead of a private window.

## 3. Headless Chromium (eval `browser`, JS)
- **A drive with `tools/gate-driver.mjs` from an empty folder** (used 2026-12-23; `W` = your folder under `.planning/`, `T` = the `tools` folder, both absolute as `C:/…`):
  ```bash
  mkdir -p $W/drive && cd $W/drive && bun add puppeteer-core
  echo '{"8301":"web-new","8302":"web-master","8303":"web-master"}' > serve-map.json   # clients A, N, B; the builds are $W/web-new and $W/web-master
  node -e "require('fs').writeFileSync('accounts.json', JSON.stringify({password: 'Dr' + require('crypto').randomBytes(9).toString('base64url') + '7a', accounts: {}}))"
  ```
  - The builds: §2, once in your worktree and once in one of `origin/master`; copy each `frontend/build/web` to `$W/web-new` or `$W/web-master`. `ALLOWED_ORIGINS` in `.env.staging` must hold the origins `:8301` to `:8303`.
  - Then three long-lived jobs from the repo root, one after the other: `node $T/web-drive-serve.mjs $W/drive $W`, `bun $T/gate-driver.mjs launcher`, `DRIVE_WORK=$W/drive bun $T/gate-driver.mjs`.
  - First steps for `bun $T/gate-driver.mjs run`, in ONE block (the `@@` blocks of a run all start together): `await newAccount('a', '<new name>')` per account, then `open('A')`, `logIn('A', users.a)`, `later('A')`, `look('A')`. Habits of the helpers: `pr-row-36/drive.md` § Recipes. Limits of the test server, all per address: 30 sign-ins in 15 minutes, 10 registrations an hour, 60 `subscribe` frames in 15 minutes with three per start (`traps.md`); `docker restart fireplace-staging-backend-1` clears them.
- **Since 2026-12-22 the web drives use real Chromes, one profile per device, and a file of helpers:** `tools/web-drive-lib.js` (start, attach, log in, link steps, write, read a chat, the diagnostic log, a new key, a hanging decrypt, a clock ahead) with `tools/web-drive-serve.mjs` (which build each origin serves) and `tools/hide-window.js` (a window that is really hidden: a page with the driver attached stays "visible"). Worked example with recipes: `pr-2.4-3/drive.md`. The shim below is for a headless page only.
- **A slow, breaking or silent line for ONE device, web or phone:** `tools/slow-line.mjs`, the app untouched; how to start it and what it can tell: `pr-row-54/drive.md` § Recipes. A bug that needs a bad line shows on this PC only that way: staging answers within a millisecond.
- The app must believe it runs standalone, or device linking stays off (traps.md "Headless Chromium is not a standalone PWA"). Open the tab like this:
  ```js
  const A = await browser.open({ name: "A", url: "about:blank", app: "chromium" });
  await A.run(async ({page}) => {
    await page.setViewport({width: 420, height: 860});
    await page.evaluateOnNewDocument(() => { const orig = window.matchMedia.bind(window);
      window.matchMedia = (q) => /display-mode:\s*standalone/.test(q)
        ? new Proxy(orig('(min-width: 0px)'), {get:(t,p)=> p==='matches' ? true : (typeof t[p]==='function' ? t[p].bind(t) : t[p])})
        : orig(q); });
    await page.goto('http://127.0.0.1:8301/', {waitUntil: 'load'});
  });
  ```
- Microphone, notifications and clipboard: `page.browserContext().overridePermissions('http://127.0.0.1:8301', ['microphone','notifications','clipboard-read','clipboard-write'])`. Repeat it after a reload. The recording then uses the PC's real default microphone, so a voice note needs a microphone attached to the PC, or a Chrome of your own with `--use-fake-device-for-media-stream --use-fake-ui-for-media-stream`, which hears a beep.
- Coordinates at 420×860: first chat row (200,100), composer (220,811), mic button (377,811), back (40,34). Type with `page.keyboard.type(text, {delay: 40})`, then `Enter`.
- Offline: `page.setOfflineMode(true/false)` cuts requests and NEW connections only; a websocket that is open stays open and still delivers (step 8 of the 4a gate was not valid the first time). For a real cut use `docker pause` of the backend for 50 s (§1), with the page offline too if it must not come back.
- Websocket capture: `page.target().createCDPSession()`, then `Network.enable` and listen to `Network.webSocketCreated`, `…Closed`, `…FrameSent`, `…FrameReceived` and `…FrameError`.
  - Enable the session BEFORE the socket opens, or its URL is never recorded.
  - Box frames share the engine.io socket, so filter payloads on `/box`, not URLs.
- Diag markers on web: Settings → Prywatność i bezpieczeństwo → long-press the shield ("hacker mode") → scroll to the E2E diagnostic log → Copy. Then run `navigator.clipboard.readText()` in the page (with `clipboard-read` granted and the page focused) and count the markers. A reload loses the in-RAM part (traps.md).

## 3a. The same without OMP's eval (Claude Code or any harness): Chrome plus Playwright over CDP
**Shorter since the gate of 4a:** `tools/gate-driver.mjs` keeps the connections alive between shell calls and loads the web, server and emulator helpers (`release-4a/drive.md` § Recipes). The rest of this section is for a single script without it.

§3 runs only inside OMP: `browser.open` and its tabs that stay open between calls are OMP's eval tool. Elsewhere, drive a Chrome you start yourself. Checked 2026-12-21 with Chrome 159 and the Playwright 1.62.1 already in `scripts/smoke/node_modules` (nothing to install); the release-1 drive ran this way (`release-1/drive-untested.md` § Recipes learnt here).
- **Start Chrome as a background job of the LEAD session** (a job started by a helper agent ends when the helper answers):
  `"/c/Program Files/Google/Chrome/Application/chrome.exe" --user-data-dir=<dir under .planning/> --remote-debugging-port=<port> --no-first-run --window-size=436,960 --app=http://127.0.0.1:8301/`
  - `--app` makes `display-mode: standalone` true without the §3 shim, and it stays true after a reload. `--window-size=436,960` gave an inner size of 420×921.
  - One Chrome per account, each with its own profile directory and port (A on `:8301`, C on `:8302`). The profile directory IS the account (Signal keys, IndexedDB): never delete it, and never run two Chromes on copies of it. A browser started by `chromium.launch()` has a throwaway profile, so the account is gone when the script ends.
- **Drive it with short Node scripts run from the shell.** Each one attaches, acts and leaves:
  ```js
  import { createRequire } from 'module';
  const require = createRequire('<repo root>/scripts/smoke/package.json'); // playwright resolves only from there
  const { chromium } = require('playwright');
  const browser = await chromium.connectOverCDP('http://127.0.0.1:<port>');
  const context = browser.contexts()[0], page = context.pages()[0];
  // … act …
  await browser.close(); // over CDP this only disconnects; the window stays
  ```
  Quit Chrome at cleanup with `(await browser.newBrowserCDPSession()).send('Browser.close')`.
- **The §3 calls under their Playwright names:**
  - `page.setViewport` → `page.setViewportSize`;
  - `page.evaluateOnNewDocument` → `context.addInitScript`;
  - `browserContext().overridePermissions(origin, perms)` → `context.grantPermissions(perms, {origin})`;
  - `page.setOfflineMode` → `context.setOffline` (the same limit as in §3: an open websocket stays open);
  - `page.target().createCDPSession()` → `context.newCDPSession(page)`.
- **What ends when the script that set it exits** (each checked): offline emulation (the next script's fetch was online again), an init script (gone at the next reload), an emulated viewport (420×860 read back as 500×865), and a permission grant (the release-1 recipe). So a step that needs the tab offline, or a page hook (the websocket capture, a clipboard hook), runs inside ONE script that stays alive for the whole step: go offline, act, wait, go online, read the result. A script that exits early leaves the tab ONLINE, and the step then proves nothing. "Frame delivered, answer lost" needs no driver: use `docker pause` (§1).
- Shell state does not carry from one shell call to the next in Claude Code: export the VAPID keys and `ALLOWED_ORIGINS` in the same call as `staging.ps1 up`. Run a `.ps1` as `powershell -NoProfile -File <script>`, and keep multi-line PowerShell (the §2 build) in a `.ps1` file under `.planning/`, not inline.

## 4. Android over adb (eval Python)
Outside OMP: save these helpers as a `.py` file under `.planning/` and run it with `python`; nothing stays loaded between calls. Always pass the serial: a bare `adb` goes to whichever phone is attached. Git Bash rewrites an argument that starts with `/` (`/sdcard/…`) into a Windows path: prefix such a command with `MSYS_NO_PATHCONV=1`, or keep the path inside the Python helper.
```python
import subprocess
def adb(s, *a, timeout=60): return subprocess.run(["adb", "-s", s, *a], capture_output=True, timeout=timeout).stdout
def sh(s, cmd, timeout=60): return adb(s, "shell", cmd, timeout=timeout).decode(errors="replace")
def tap(s, x, y): sh(s, f"input tap {x} {y}")
def key(s, *k): sh(s, "input keyevent " + " ".join(map(str, k)))
# screenshot: PIL.Image.open(io.BytesIO(adb(s, "exec-out", "screencap", "-p")))
```
- Samsung `R8YW3175YJY`, 1080×2408. Scale a 360-px-wide screenshot by 3 to get tap points. A voice note's play button sits at x ≈ 46·3.
- Debug APK: `flutter build apk --debug --dart-define=BASE_URL=http://localhost:3100`, then `adb install -r` (never uninstall), then `adb reverse tcp:3100 tcp:3100`.
- Keep it awake: `svc power stayon usb`; undo with `svc power stayon false` and `adb reverse --remove-all`.
- Unlock: swipe up, `input text <PIN from the owner>`, keyevent 66.
- After a reinstall the "Chroń swoje kontakty" sheet opens first: tap "Później" before anything else.
- Playback proof: take screenshots every ~0.8 s while it plays, crop the time label, and run `logcat -c` before / `logcat -d` after. The system's `AudioTrack stop() called with N frames delivered` line still shows, though the app's own `[E2E-FLOW]` lines never reach logcat on a debug build (traps.md); N / 48000 = seconds.
- Emulator: AVD `umbra_drive`, SDK `F:\Android\Sdk` (`emulator.exe -avd umbra_drive -port 5560 -no-snapshot-save -memory 4096`), serial `emulator-5560`. For a gate that must start from the PUBLISHED APK: `umbra_gate4a` (`release-4a/drive.md` § Setup).

## 5. Cleanup
Stop the web services, kill the emulator, turn off stayon, remove the reverse rules. Leave staging up only if the next step needs it, and say so in the summary.

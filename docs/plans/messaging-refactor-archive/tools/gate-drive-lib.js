// Helpers of the release gates outside OMP, on top of web-drive-lib.js: the web clients,
// the staging server and an Android emulator. gate-driver.mjs loads both files.
// Grown at the gate of release 4a (../release-4a/drive.md, "Recipes"). Names of the
// app's buttons are the Polish ones. No password here: accounts.json (gitignored) has it.

// ---------- Web ----------
// this harness: Chromes outlive the driver (a hard end loses localStorage, #329)
globalThis.spawnChrome = async (name, path, quiet = true) => {
  const [dbg, port, pos] = ports[name];
  const flags = quiet ? ['--disable-backgrounding-occluded-windows', '--disable-renderer-backgrounding', '--disable-background-timer-throttling', '--disable-features=CalculateNativeWinOcclusion'] : [];
  await fetch('http://127.0.0.1:9778/', { method: 'POST', body: JSON.stringify({ cmd: [CHROME, `--user-data-dir=${WORK}/drive/${name}`, `--remote-debugging-port=${dbg}`, '--no-first-run', '--no-default-browser-check', '--use-fake-device-for-media-stream', '--use-fake-ui-for-media-stream', ...flags,
    '--window-size=436,960', `--window-position=${pos},0`, `--app=http://127.0.0.1:${port}/${path}`] }) });
};
globalThis.shot = (name, file = `shot-${name}.png`) => tabs[name].screenshot(`${WORK}/${file}`);
globalThis.reattach = async () => { for (const n of Object.keys(ports)) { try { await fetch(`http://127.0.0.1:${ports[n][0]}/json/version`); await attach(n); print('attached', n); } catch { /* not running */ } } };
print('booted');
/** Types into the field at (x,y) until it holds exactly [text]. */
globalThis.fill = async (n, x, y, text) => {
  for (let i = 0; i < 4; i++) {
    await at(n, x, y); await sleep(350); await clearField(n); await sleep(150); await keys(n, text); await sleep(350);
    const f = (await nodes(n)).filter((q) => q.role === 'input').sort((a, b) => Math.abs(a.y - y) - Math.abs(b.y - y))[0];
    if (f && f.text.slice(f.text.indexOf('=') + 1) === text) return;
  }
  throw new Error(`${n}: the field does not take the text`);
};
globalThis.logIn = async (n, user) => {
  const f = (await nodes(n)).filter((x) => x.role === 'input'); if (f.length < 2) { await look(n); throw new Error(`${n}: no login form`); }
  await fill(n, f[0].x, f[0].y, user); const g = (await nodes(n)).filter((x) => x.role === 'input'); await fill(n, g[1].x, g[1].y, PW);
  await tap(n, 'Zaloguj się', { role: 'button', after: 7000 }); await sem(n);
};
globalThis.seq = (p, a, b) => Array.from({ length: b - a + 1 }, (_, i) => `${p}${String(a + i).padStart(2, '0')}`);
/** Texts of the open chat (bottom part), one per line. */
globalThis.rows = async (n, max = 30) => (await nodes(n)).filter((x) => x.w > 200 && x.y > 50 && x.y < 852 && x.role !== 'textarea').slice(-max).map((x) => x.text.slice(0, 150)).join('\n');
globalThis.last = async (n, k) => (await rows(n, k)).replace(/\n/g, ' ¦ ');
/** Waits until [test] of the page's nodes holds (the pages draw 1 frame a second while the monitor sleeps). */
globalThis.until = async (n, test, ms = 9000) => { const t0 = Date.now(); while (Date.now() - t0 < ms) { const v = await nodes(n); if (test(v)) return v; await sleep(200); } return null; };
/** Opens the chat with [who] from anywhere, each step checked before the next. */
globalThis.openChat = async (n, who) => {
  const isBack = (x) => x.role === 'button' && x.text === 'Wstecz'; const isHead = (x) => x.y < 60 && x.text.includes(who) && !x.text.includes('#');
  for (let i = 0; i < 5; i++) {
    const v = await nodes(n); const b = v.find(isBack);
    if (b && v.some(isHead) && v.some((x) => x.role === 'textarea' || x.text === 'Otwórz panel emoji')) return;
    if (b) { const key = v.map((x) => x.text).join(); await at(n, b.x, b.y); await until(n, (w) => w.map((x) => x.text).join() !== key && !w.some((x) => isBack(x) && x.y === b.y && w.length === v.length), 6000); await sleep(900); continue; }
    const row = v.find((x) => x.role === 'button' && x.w > 390 && new RegExp(`(^|\\s)${who}(\\s|$)`).test(x.text));
    if (row) { await at(n, row.x, row.y); await until(n, (w) => w.some(isBack) && w.some(isHead), 9000); await sleep(1200); continue; }
    const tab = v.find((x) => x.role === 'button' && x.text === 'Czaty'); if (tab) { await at(n, tab.x, tab.y); await sleep(1500); } else await sleep(1500);
  }
  await look(n, 12); throw new Error(`${n}: chat ${who} did not open`);
};
/** Sends [texts] one by one; presses only a button named "Wyślij" (an empty composer has the microphone there), waits up to 6 s for the row. */
globalThis.burst = async (n, texts) => {
  const there = async (t) => (await nodes(n)).some((x) => x.role !== 'textarea' && x.w > 100 && x.text.includes(t));
  for (const t of texts) {
    let ok = false;
    for (let i = 0; i < 3 && !ok; i++) {
      await at(n, 4, 300); await sleep(160); await tabs[n].evaluate(() => { for (const q of document.querySelectorAll('textarea, input')) q.value = ''; });
      const c = await composer(n); if (!c) throw new Error(`${n}: no text box`); await at(n, c.x, c.y); await sleep(1100); await insert(n, t);
      let b; for (let k = 0; k < 40 && !b; k++) { await sleep(150); b = (await nodes(n)).find((x) => x.role === 'button' && x.text.startsWith('Wyślij') && !x.text.includes('głosow')); }
      if (!b) continue; await at(n, b.x, b.y);
      for (let k = 0; k < 40 && !ok; k++) { await sleep(150); ok = await there(t); }
    }
    if (!ok) { print(`${n}: "${t}" does not show`); return; }
  }
};
globalThis.btns = async (n) => print(`${n}: ` + (await nodes(n)).filter((x) => ['button', 'menuitem', 'checkbox', 'switch', 'radio'].includes(x.role) || x.y > 850).map((x) => `[${x.x},${x.y}] ${x.text.slice(0, 60)}`).join(' | '));
/** Picks [files] through the page's file chooser, opened by a click at (x,y). */
globalThis.pick = (n, x, y, files) => tabs[n].run(async ({ page }, a) => { const [ch] = await Promise.all([page.waitForFileChooser({ timeout: 8000 }), page.mouse.click(a.x, a.y)]); await ch.accept(a.files); }, { args: [{ x, y, files }] });
globalThis.act = async (n, row, own, ...taps) => { await menu(n, row, own); for (const t of taps) await tap(n, t, { role: 'button', after: 900 }); };
globalThis.attach1 = async (n, file) => { if (!(await find(n, 'Załącznik', { role: 'button', wait: 300 }))) { const c = await composer(n); await at(n, 27, c.y - 3); await sleep(900); } const b = await find(n, 'Załącznik', { role: 'button' }); await pick(n, b.x, b.y, [`${WORK}/${file}`]); await sleep(2200); };
/** Every match of [re] in the open chat, scrolled until three views in a row bring nothing new. */
globalThis.countAll = async (n, re) => { const seen = new Map(); let idle = 0; for (let i = 0; i < 40 && idle < 4; i++) { const before = seen.size; const v = new Map(); for (const x of await nodes(n)) if (x.w > 200 && x.y > 120) for (const m of x.text.matchAll(re)) v.set(m[0], (v.get(m[0]) ?? 0) + 1); for (const [k, c] of v) seen.set(k, Math.max(c, seen.get(k) ?? 0)); idle = seen.size === before ? idle + 1 : 0; await wheel(n, -500); await sleep(450); } const keys = [...seen.keys()].sort(); return { n: keys.length, twice: keys.filter((k) => seen.get(k) > 1), keys }; };
globalThis.wants = (p, k) => Array.from({ length: k }, (_, i) => p + String(i + 1).padStart(2, '0'));
globalThis.reopen = async (n) => { await closeDevice(n); await sleep(1200); await open(n); await later(n, 1500); };
/** Cuts requests and NEW connections of page [n], not a websocket that is open already. */
globalThis.net = (n, on) => tabs[n].run(async ({ page }, a) => { await page.setOfflineMode(!a); }, { args: [on] });
globalThis.vis = (n) => tabs[n].evaluate(() => `${document.visibilityState} mark=${window.__mark ?? 'none'}`);
globalThis.win = (n, bounds) => tabs[n].run(async ({ page }, b) => { const c = await page.createCDPSession(); const { windowId } = await c.send('Browser.getWindowForTarget'); await c.send('Browser.setWindowBounds', { windowId, bounds: b }); await c.detach(); }, { args: [bounds] });

// ---------- The staging server ----------
/** docker(...): `pause` and `unpause` of the backend is the only real cut; net(n, false) leaves an open websocket alive. */
globalThis.docker = async (...a) => { const p = Bun.spawn(['docker', ...a], { stdout: 'pipe', stderr: 'pipe' }); const o = (await new Response(p.stdout).text()) + (await new Response(p.stderr).text()); return o.trim(); };
/** Connections open on the backend's own port, read inside its container. */
globalThis.serverSockets = async () => (await docker('exec', 'fireplace-staging-backend-1', 'cat', '/proc/net/tcp', '/proc/net/tcp6')).split('\n').filter((l) => /:0BB8 \S+ 01 /.test(l)).length;

// ---------- Android (always by serial) ----------
// ---------- Android (always by serial) ----------
globalThis.ADB = DRIVE.adb; globalThis.EMU = DRIVE.emulator; // never a bare adb: a phone may be attached
globalThis.adb = async (...a) => { const p = Bun.spawn([ADB, '-s', EMU, ...a], { stdout: 'pipe', stderr: 'pipe' }); const [o, e] = await Promise.all([new Response(p.stdout).text(), new Response(p.stderr).text()]); await p.exited; return (o + e).trim(); };
globalThis.sh = (c) => adb('shell', c);
/** The screen as labelled nodes (content-desc, text, hint), from a fresh dump. */
globalThis.ui = async () => {
  await sh('rm -f /sdcard/g4.xml'); let x = '';
  for (let i = 0; i < 4 && !x.includes('<node'); i++) { await sh('uiautomator dump /sdcard/g4.xml'); x = await sh('cat /sdcard/g4.xml 2>/dev/null'); }
  const dec = (s) => s.replace(/&#(\d{4,});/g, (_, c) => String.fromCodePoint(+c)).replace(/&#10;/g, ' ').replace(/&quot;/g, '"').replace(/&apos;/g, "'").replace(/&lt;/g, '<').replace(/&gt;/g, '>').replace(/&amp;/g, '&');
  return [...x.matchAll(/<node [^>]*>/g)].map(([n]) => { const g = (k) => dec(n.match(new RegExp(` ${k}="([^"]*)"`))?.[1] ?? ''); const b = g('bounds').match(/\d+/g).map(Number); return { text: [g('content-desc'), g('text'), g('hint')].filter(Boolean).join(' ~ ').replace(/\s+/g, ' ').trim(), cls: g('class').split('.').pop(), click: g('clickable') === 'true', x: (b[0] + b[2]) >> 1, y: (b[1] + b[3]) >> 1, w: b[2] - b[0], h: b[3] - b[1] }; }).filter((n) => n.text || n.cls === 'EditText');
};
globalThis.emuLook = async (max = 40) => { print('--- emulator\n' + (await ui()).slice(0, max).map((n) => `${n.cls}${n.click ? '*' : ''} [${n.x},${n.y} ${n.w}x${n.h}] ${n.text.slice(0, 130)}`).join('\n')); };
globalThis.emuShot = async (f = 'shot-emu.png') => { const p = Bun.spawn([ADB, '-s', EMU, 'exec-out', 'screencap', '-p'], { stdout: 'pipe' }); await Bun.write(`${WORK}/${f}`, await new Response(p.stdout).arrayBuffer()); };
globalThis.emuFind = async (t, { exact = false, wait = 8000, last = false } = {}) => { const until = Date.now() + wait; for (;;) { const h = (await ui()).filter((n) => (exact ? n.text === t : n.text.includes(t))); if (h.length) return last ? h.at(-1) : h[0]; if (Date.now() > until) return null; await sleep(400); } };
globalThis.emuTap = async (t, o = {}) => { const n = await emuFind(t, o); if (!n) { await emuLook(); throw new Error(`emulator: no "${t}"`); } await sh(`input tap ${n.x} ${n.y}`); await sleep(o.after ?? 900); return n; };
globalThis.emuType = async (s) => { await sh(`input text '${s.replace(/ /g, '%s')}'`); await sleep(400); };
globalThis.emuStart = async () => { started('emu'); await sh('am start -n com.fireplace.app/.MainActivity'); };
globalThis.emuSay = async (t) => { const c = (await ui()).filter((n) => n.cls === 'EditText').at(-1); await sh(`input tap ${c.x} ${c.y}`); await sleep(700); await emuType(t); await sleep(400); await emuTap('Wyślij', { after: 700 }); };
globalThis.emuRows = async (max = 14) => (await ui()).filter((n) => n.w > 600 && n.y > 300 && n.cls !== 'EditText').slice(-max).map((n) => n.text.slice(0, 130)).join('\n');
globalThis.emuHold = async (text) => { const n = (await ui()).filter((x) => x.w > 600 && x.y > 300 && x.text.startsWith(text)).at(-1); if (!n) { await emuLook(); throw new Error(`emulator: no row ${text}`); } return n; };
/** Long-presses the emulator's row [text] (own rows stand right) and taps [taps]. */
globalThis.emuAct = async (text, own, ...taps) => { const n = await emuHold(text); const x = own ? 960 : 130; await sh(`input swipe ${x} ${n.y} ${x} ${n.y} 800`); await sleep(700); for (const t of taps) await emuTap(t, { after: 900 }); };
globalThis.emuBack = async () => { if (/mInputShown=true/.test(await sh('dumpsys input_method | grep -o mInputShown=[a-z]*'))) { await sh('input keyevent 4'); await sleep(500); } await sh('input keyevent 4'); await sleep(900); };
globalThis.emuHide = async () => { if (/mInputShown=true/.test(await sh('dumpsys input_method | grep -o mInputShown=[a-z]*'))) { await sh('input keyevent 4'); await sleep(500); } };
/** Only this app's notification records, with what a person sees. */
globalThis.appCards = async () => { const t = await sh('dumpsys notification --noredact'); const recs = t.split(/(?=NotificationRecord\()/).filter((r) => /^NotificationRecord\([^)]*pkg=com\.fireplace/.test(r)); const seen = new Set(); return recs.map((r) => { const id = /id=(-?\d+) tag=(\S+)/.exec(r); const k = id?.[0]; if (seen.has(k)) return null; seen.add(k); return [k, /android\.title=(.*)/.exec(r)?.[1], /android\.text=(.*)/.exec(r)?.[1], 'when ' + /when=(\d+)/.exec(r)?.[1], /channel=(\S+)/.exec(r)?.[0], /importance=(\d)/i.exec(r)?.[0]].join(' | '); }).filter(Boolean).join('\n') || 'no card'; };
/** How many times this app started a player, from the system's own audio log. */
globalThis.plays = async () => { const uid = Number(/uid=(\d+)|userId=(\d+)/.exec(await sh('dumpsys package com.fireplace.app | grep -m1 -E "userId=|uid="'))?.slice(1).find(Boolean)); const t = await sh('dumpsys audio'); return t.split('\n').filter((l) => new RegExp(`(uid:?|/u/pid:|u/pid:)\\s*${uid}|${uid}/`).test(l) && /started|new player/.test(l)).map((l) => l.trim().slice(0, 140)); };
globalThis.emuCold = async (want, max = 20) => { const t0 = Date.now(); await emuStart(); for (let i = 0; i < max; i++) { await sleep(600); const l = (await ui()).filter((n) => n.w > 900 && n.y > 300 && n.y < 1300).map((n) => n.text); if (l.some((x) => want.test(x))) return print('newest in the list after', (Date.now() - t0) / 1000, 's:', l.join(' | ')); } print('NOT within', (Date.now() - t0) / 1000, 's'); };
/** Texts for an app Android has frozen and the server has dropped (issue #176): [chat] is open on the emulator, Home, server paused 50 s, three texts from web client [from], app back. Android may freeze the app only during the pause: read the printed state. */
globalThis.emuCut = async (tag, chat, from) => {
  await emuStart(); await sleep(4000); if (!(await ui()).some((x) => x.text === chat && x.y < 300)) { await emuBack(); await emuTap(chat); await sleep(1500); } const ver = (await sh('dumpsys package com.fireplace.app | grep versionCode')).trim(); const pid = (await sh('pidof com.fireplace.app')).trim(); const base = await serverSockets(); const isFrozen = async () => /isFrozen=true/.test(await sh('dumpsys activity processes com.fireplace.app'));
  print(ver, clock(), 'sockets', base, 'last row:', (await emuRows(1)));
  await sh('input keyevent 3'); let f = false; for (let i = 0; i < 8 && !f; i++) { await sleep(1500); f = await isFrozen(); } print('frozen:', f, clock());
  await docker('pause', 'fireplace-staging-backend-1'); await sleep(50000); await docker('unpause', 'fireplace-staging-backend-1'); let s = 0; for (let i = 0; i < 20; i++) { await sleep(1000); s = await serverSockets(); if (s === base - 2 && i > 8) break; } print('after the cut: sockets', s, 'of', base, 'frozen:', await isFrozen());
  const q0 = new Set((await queued()).split('\n')); await burst(from, [`${tag}1 cut`, `${tag}2 cut`, `${tag}3 cut`]); await sleep(1200); print('new in the queues:', (await queued()).split('\n').filter((l) => !q0.has(l)).join(' ; '), 'sockets', await serverSockets());
  const t1 = Date.now(); await emuStart(); let ok; for (let i = 0; i < 20; i++) { if ((await emuRows(3)).includes(`${tag}3 cut`)) { ok = (Date.now() - t1) / 1000; break; } await sleep(200); } print('in the open chat after', ok ?? 'NEVER', 's; same process:', pid === (await sh('pidof com.fireplace.app')).trim(), '\n', (await emuRows(5)).replace(/\n/g, ' ¦ ')); await emuShot(`emucut-${tag}.png`); };

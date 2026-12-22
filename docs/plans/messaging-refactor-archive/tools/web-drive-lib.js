// Helpers of the web drives of the messaging refactor, for OMP's JavaScript eval
// (grown over PRs 2.4-2 and 2.4-3; see ../pr-2.4-3/drive.md and ../drive-kit.md).
// Staging runs on :3100 (drive-kit §1), web-drive-serve.mjs serves the builds.
// Load in an eval cell, then go on where the last cell or kernel stopped:
//   globalThis.DRIVE = { work: '<repo>/.planning/<task>', accounts: '<repo>/.planning/<task>/accounts.json' };
//   (0, eval)((await Bun.file('<this file>').text()).replace(/^const /gm, 'var ')); await setUp();
//   await open('A');            // starts Chrome A and attaches; after a kernel restart too
// accounts.json: { "password": "…", "accounts": { "A": "<username>", … } }, gitignored, never committed.
// The Chromes are children of the eval kernel: they end with it, their profiles stay.
const CHROME = 'C:/Program Files/Google/Chrome/Application/chrome.exe';
const WORK = DRIVE.work;
const ACCOUNTS = DRIVE.accounts;
globalThis.ports = { A: [9401, 8301, 0], N: [9402, 8302, 440], B: [9403, 8303, 880], D: [9404, 8304, 1320], E: [9405, 8311, 200], F: [9406, 8312, 640] };
globalThis.procs = globalThis.procs ?? {};
globalThis.tabs = globalThis.tabs ?? {};
globalThis.starts = globalThis.starts ?? [];
globalThis.sleep = (ms) => Bun.sleep(ms);
globalThis.clock = () => new Date().toTimeString().slice(0, 8);

// ---------- Accounts, database, builds ----------
globalThis.psql = async (sql) => { const p = Bun.spawn(['docker', 'exec', 'fireplace-staging-db-1', 'psql', '-U', 'postgres', '-d', 'chatdb', '-Atc', sql], { stdout: 'pipe', stderr: 'pipe' }); return ((await new Response(p.stdout).text()) + (await new Response(p.stderr).text())).trim(); };
globalThis.setUp = async () => {
  const a = JSON.parse(await Bun.file(ACCOUNTS).text());
  globalThis.PW = a.password; globalThis.users = a.accounts; globalThis.uid = {}; globalThis.handles = {};
  for (const n of Object.keys(users)) {
    const r = await psql(`select id || '|' || username || '#' || tag from users where username='${users[n]}'`);
    uid[n] = Number(r.split('|')[0]); handles[n] = r.split('|')[1];
  }
  print('accounts', JSON.stringify(uid));
};
/** A new throwaway account, by REST. */
globalThis.newAccount = async (n, username) => {
  users[n] = username;
  const r = await fetch('http://localhost:3100/auth/register', { method: 'POST', headers: { 'content-type': 'application/json' }, body: JSON.stringify({ username, password: PW }) });
  await Bun.write(ACCOUNTS, JSON.stringify({ password: PW, accounts: users })); print(n, r.status); await setUp();
};
/** Which build a device's origin serves; it changes with the device's next start. */
globalThis.build = async (name) => JSON.parse(await Bun.file(`${WORK}/serve-map.json`).text())[ports[name][1]];
globalThis.serve = async (name, dir) => { const m = JSON.parse(await Bun.file(`${WORK}/serve-map.json`).text()); m[ports[name][1]] = dir; await Bun.write(`${WORK}/serve-map.json`, JSON.stringify(m)); };
/** Frames waiting per queue. */
globalThis.queued = async () => psql(`select encode(substring(q.rid from 1 for 4),'hex') || ' ' || q.kind || ' ' || count(m.id) || ' (quiet ' || count(m.id) filter (where m.quiet) || ')' from box_queues q join box_msgs m on m.rid=q.rid group by q.rid, q.kind order by 1`);

// ---------- Devices: one Chrome profile each ----------
/** App starts count: about 20 in 15 minutes and the box refuses subscribes (row 26). */
globalThis.started = (n) => { starts.push([Date.now(), n]); const recent = starts.filter(([t]) => Date.now() - t < 15 * 60e3).length; if (recent > 15) print(`!! ${recent} starts in 15 minutes`); return recent; };
globalThis.spawnChrome = (name, path) => {
  const [dbg, port, pos] = ports[name];
  procs[name] = Bun.spawn([CHROME, `--user-data-dir=${WORK}/drive/${name}`, `--remote-debugging-port=${dbg}`, '--no-first-run', '--no-default-browser-check',
    '--disable-backgrounding-occluded-windows', '--disable-renderer-backgrounding', '--disable-background-timer-throttling', '--disable-features=CalculateNativeWinOcclusion',
    '--window-size=436,960', `--window-position=${pos},0`, `--app=http://127.0.0.1:${port}/${path}`], { stdout: 'ignore', stderr: 'ignore' });
};
globalThis.startChrome = async (name) => { spawnChrome(name, ''); started(name); };
/** Adopts the page of a running Chrome. */
globalThis.attach = async (name) => {
  const app = `http://127.0.0.1:${ports[name][0]}`;
  const t = await browser.targets({ app });
  tabs[name] = await browser.open({ name, app, target: t.find((x) => x.url.includes('127.0.0.1:83')).target, persist: true });
};
/** Starts a device and waits until its app can be read. */
globalThis.open = async (name) => { await startChrome(name); await sleep(9000); await attach(name); await sem(name); await sleep(1500); };
/** Really closed: the Chrome of [name] ends (about:blank would keep the page and its socket). */
globalThis.closeDevice = async (n) => {
  try { await browser.close({ name: n }); } catch { /* not attached */ }
  const { webSocketDebuggerUrl } = await (await fetch(`http://127.0.0.1:${ports[n][0]}/json/version`)).json();
  const ws = new WebSocket(webSocketDebuggerUrl); await new Promise((r, j) => { ws.onopen = r; ws.onerror = j; });
  ws.send(JSON.stringify({ id: 1, method: 'Browser.close' })); await sleep(3000);
};
globalThis.restart = async (name, wait = 7500) => { started(name); await tabs[name].goto(`http://127.0.0.1:${ports[name][1]}/`); await sleep(wait); await sem(name); };
globalThis.away = async (name) => { await tabs[name].goto('about:blank'); await sleep(800); };
/** The browser data of the device's origin is lost: the next login mints a new identity key. */
globalThis.clearOrigin = async (name) => {
  await away(name);
  await tabs[name].run(async ({ page }, o) => { const c = await page.createCDPSession(); await c.send('Storage.clearDataForOrigin', { origin: o, storageTypes: 'all' }); await c.detach(); }, { args: [`http://127.0.0.1:${ports[name][1]}`] });
  await sleep(600);
};
/** The device's Chrome on a page of its origin without the app (the server answers /nothing-here). */
globalThis.startBlank = async (name) => { spawnChrome(name, 'nothing-here'); await sleep(5000); await attach(name); };
/** Opens the app with the Signal session [own]-[peer] busy, as a second tab of the app would keep it: the first read of [peer] hangs in its decrypt until `window.__release()`. After [startBlank]. The peer's device 1; another device's lock name ends in -d<device id>. */
globalThis.openBusy = async (name, own, peer) => {
  started(name);
  await tabs[name].run(async ({ page }, a) => {
    await page.evaluateOnNewDocument((lock) => {
      window.__held = 0;
      navigator.locks.request(lock, () => { window.__held = Date.now(); return new Promise((r) => { window.__release = r; }); });
    }, `fireplace-e2e-session-${a.own}-${a.peer}`);
    await page.goto(a.url);
  }, { args: [{ own, peer, url: `http://127.0.0.1:${ports[name][1]}/` }] });
  await sleep(8000); await sem(name);
};
globalThis.release = (name) => tabs[name].evaluate(() => window.__release());
globalThis.locksOf = (n) => tabs[n].evaluate(async () => { const q = await navigator.locks.query(); return JSON.stringify({ held: q.held.map((l) => l.name), pending: q.pending.map((l) => l.name) }); });
/** Opens the app with its clock [days] ahead. After [startBlank]. */
globalThis.openAhead = async (name, days) => {
  started(name);
  await tabs[name].run(async ({ page }, a) => {
    await page.evaluateOnNewDocument((ms) => { const D = Date; window.Date = class extends D { constructor(...x) { if (x.length) super(...x); else super(D.now() + ms); } static now() { return D.now() + ms; } }; }, a.days * 864e5);
    await page.goto(a.url);
  }, { args: [{ days, url: `http://127.0.0.1:${ports[name][1]}/` }] });
  await sleep(9000); await sem(name);
};
/** The rows this browser holds, counted per account and family (key names only). */
globalThis.stored = (n) => tabs[n].evaluate(async () => {
  const names = Object.keys(localStorage).map((k) => 'ls ' + k.replace(/^flutter\./, ''));
  for (const { name } of await indexedDB.databases()) {
    const db = await new Promise((r, j) => { const q = indexedDB.open(name); q.onsuccess = () => r(q.result); q.onerror = () => j(q.error); });
    for (const s of db.objectStoreNames) for (const k of await new Promise((r) => { const q = db.transaction(s).objectStore(s).getAllKeys(); q.onsuccess = () => r(q.result); q.onerror = () => r([]); })) names.push(`idb ${String(k).slice(0, 80)}`);
    db.close();
  }
  const groups = {};
  for (const k of names) { const g = k.replace(/\d{6,}/g, '#').replace(/(e2e_\d+_[a-z]+(?:_v\d+)?)_.*$/i, '$1_*'); groups[g] = (groups[g] ?? 0) + 1; }
  return groups;
});
globalThis.rowsOfAccount = (groups, id) => Object.entries(groups).filter(([k]) => k.includes(`e2e_${id}_`)).map(([k, v]) => `${k}: ${v}`).sort().join('\n');

// ---------- Reading and touching a page ----------
globalThis.sem = async (name) => { await tabs[name].evaluate(() => { const p = document.querySelector('flt-semantics-placeholder'); if (p) p.click(); }); await sleep(500); };
globalThis.nodes = (name) => tabs[name].evaluate(() => {
  const out = []; const seen = new Set();
  for (const e of document.querySelectorAll('flt-semantics, flt-semantics input, flt-semantics textarea')) {
    const own = e.getAttribute('aria-label') ?? (e.tagName === 'INPUT' || e.tagName === 'TEXTAREA' ? (e.getAttribute('placeholder') ?? '') + '=' + e.value : [...e.childNodes].filter((n) => n.nodeType === 3 || n.tagName === 'SPAN').map((n) => n.textContent).join(''));
    if (!own || !own.trim()) continue;
    const r = e.getBoundingClientRect();
    if (r.width < 1 || r.height < 1) continue;
    const key = own + Math.round(r.x) + ',' + Math.round(r.y);
    if (seen.has(key)) continue; seen.add(key);
    out.push({ role: e.getAttribute('role') ?? e.tagName.toLowerCase(), text: own.trim().replace(/\s+/g, ' '), x: Math.round(r.x + r.width / 2), y: Math.round(r.y + r.height / 2), w: Math.round(r.width), h: Math.round(r.height) });
  }
  return out;
});
globalThis.look = async (name, max = 60) => { const n = await nodes(name); print(`--- ${name}\n` + n.slice(0, max).map((x) => `${x.role} [${x.x},${x.y} ${x.w}x${x.h}] ${x.text.slice(0, 110)}`).join('\n')); };
globalThis.shot = (name) => tabs[name].screenshot();
globalThis.at = (name, x, y) => tabs[name].clickAt(x, y, { css: true });
globalThis.find = async (name, text, { role, exact = false, last = false, wait = 6000 } = {}) => {
  const until = Date.now() + wait;
  for (;;) {
    const hits = (await nodes(name)).filter((n) => (!role || n.role === role) && (exact ? n.text === text : n.text.includes(text)));
    if (hits.length) return last ? hits.at(-1) : hits[0];
    if (Date.now() > until) return null;
    await sleep(250);
  }
};
globalThis.tap = async (name, text, o = {}) => { const n = await find(name, text, o); if (!n) { await look(name); throw new Error(`${name}: no "${text}"`); } await at(name, n.x, n.y); await sleep(o.after ?? 500); return n; };
globalThis.keys = (name, text) => tabs[name].run(async ({ page }, t) => { await page.keyboard.type(t, { delay: 25 }); }, { args: [text] });
globalThis.insert = (name, text) => tabs[name].run(async ({ page }, t) => { await page.keyboard.sendCharacter(t); }, { args: [text] });
globalThis.clearField = (name) => tabs[name].run(async ({ page }) => { await page.keyboard.down('Control'); await page.keyboard.press('KeyA'); await page.keyboard.up('Control'); await page.keyboard.press('Backspace'); });
globalThis.wheel = (name, dy, x = 210, y = 500) => tabs[name].run(async ({ page }, a) => { await page.mouse.move(a.x, a.y); await page.mouse.wheel({ deltaY: a.dy }); }, { args: [{ dy, x, y }] });
globalThis.holdPress = async (name, x, y, ms = 650) => { await tabs[name].run(async ({ page }, a) => { await page.mouse.move(a.x, a.y); await page.mouse.down(); await new Promise((r) => setTimeout(r, a.ms)); await page.mouse.up(); }, { args: [{ x, y, ms }] }); await sleep(1000); };
globalThis.longPress = async (name, x, y, ms = 700) => { await tabs[name].run(async ({ page }, a) => { await page.mouse.move(a.x, a.y); await page.mouse.down(); await new Promise((r) => setTimeout(r, a.ms)); await page.mouse.move(210, 130, { steps: 3 }); await page.mouse.up(); }, { args: [{ x, y, ms }] }); await sleep(900); };
globalThis.hookClip = (name) => tabs[name].evaluate(() => { window.__clip = null; navigator.clipboard.writeText = async (t) => { window.__clip = t; }; });
globalThis.clip = (name) => tabs[name].evaluate(() => window.__clip);

// ---------- The app ----------
globalThis.backTo = async (name) => { for (let i = 0; i < 4; i++) { const b = (await nodes(name)).find((x) => x.role === 'button' && x.text === 'Wstecz'); if (!b) return; await at(name, b.x, b.y); await sleep(900); } };
globalThis.openChat = async (name, who) => { await backTo(name); await tap(name, 'Czaty', { role: 'button', after: 900 }); await tap(name, who, { role: 'button', after: 1500 }); };
globalThis.list = async (n) => (await nodes(n)).filter((x) => x.w > 300 && x.y > 60 && x.y < 420).map((x) => x.text).join(' || ');
/** The open chat, notes and bars included. */
globalThis.chatAll = async (n) => (await nodes(n)).filter((x) => x.w > 200 && x.y > 50 && x.y < 852 && x.role !== 'textarea').map((x) => x.text).join(' || ');
globalThis.composer = async (name) => (await nodes(name)).filter((x) => x.role === 'textarea').at(-1);
globalThis.say = async (name, text) => {
  await at(name, 4, 300); await sleep(300); // the empty margin: a row in the middle may open something
  await tabs[name].evaluate(() => { for (const t of document.querySelectorAll('textarea, input')) t.value = ''; });
  const c = await composer(name); await at(name, c.x, c.y); await sleep(350);
  await clearField(name); await sleep(150); await insert(name, text); await sleep(450);
  await at(name, 377, 872); await sleep(1100);
};
globalThis.rowOf = async (name, text) => (await nodes(name)).filter((x) => ['flt-semantics', 'button', 'group'].includes(x.role) && x.w > 300 && x.y > 60 && x.y < 852 && x.text.includes(text)).at(-1);
globalThis.menu = async (name, text, own) => { const r = await rowOf(name, text); if (!r) throw new Error(`${name}: no row ${text}`); await longPress(name, own ? 340 : 70, r.y + (r.h > 60 ? r.h / 2 - 22 : 0)); };
globalThis.later = async (n, wait = 4000) => { const l = await find(n, 'Później', { role: 'button', wait }); if (l && l.w > 200) { await at(n, l.x, l.y); await sleep(2500); } };
globalThis.logIn = async (n, user) => {
  await at(n, 214, 449); await sleep(300); await keys(n, user);
  await at(n, 214, 513); await sleep(300); await keys(n, PW);
  await tap(n, 'Zaloguj się', { role: 'button', after: 7000 }); await sem(n);
};
globalThis.signOut = async (n) => {
  await backTo(n); await tap(n, 'Ustawienia', { role: 'button', after: 1200 });
  for (let i = 0; i < 6; i++) { const w = (await nodes(n)).find((x) => x.role === 'button' && x.text === 'Wyloguj'); if (w && w.y < 800) break; await wheel(n, 500); await sleep(600); }
  await tap(n, 'Wyloguj', { role: 'button', exact: true, after: 1500 });
  await at(n, 303, 553); await sleep(5000); await sem(n); // the dialog's own button; its tick stays off
};
globalThis.sendInvite = async (from, handle) => {
  await backTo(from); await tap(from, 'Kontakty', { role: 'button', after: 1500 }); await tap(from, 'Dodaj kontakt', { role: 'button', after: 1500 });
  await at(from, 214, 154); await sleep(300); await clearField(from); await keys(from, handle);
  await tap(from, 'Znajdź użytkownika', { role: 'button', after: 2500 }); await tap(from, 'Wyślij zaproszenie', { role: 'button', after: 3000 });
};
globalThis.accept = async (n) => { await backTo(n); await tap(n, 'Kontakty', { role: 'button', after: 1500 }); await tap(n, '1 zaproszenie oczekuje', { role: 'button', after: 1500 }); await tap(n, 'Zaakceptuj', { role: 'button', after: 3000 }); };
/** Every name like [prefix]NN in the open chat, scrolling up through it. */
globalThis.count = async (n, prefix) => { const t = []; for (let i = 0; i < 6; i++) { for (const x of await nodes(n)) for (const m of x.text.matchAll(new RegExp(`${prefix}\\d\\d`, 'g'))) if (!t.includes(m[0])) t.push(m[0]); await wheel(n, -500, 210, 400); await sleep(400); } return t.sort(); };
/** The diagnostic log (this start's part and the durable one), also written to diag-<label>.txt. */
globalThis.takeLog = async (n, label = n) => {
  await backTo(n); await tap(n, 'Ustawienia', { role: 'button', after: 1200 }); await wheel(n, -3000); await sleep(900);
  await tap(n, 'Prywatność i bezpieczeństwo', { role: 'button', after: 1500 });
  if (!(await nodes(n)).some((x) => x.text === 'E2E Diagnostic Log')) { await holdPress(n, 210, 104, 1500); await sleep(800); }
  for (let i = 0; i < 14; i++) {
    const h = (await nodes(n)).find((x) => x.text === 'E2E Diagnostic Log');
    if (h && h.y < 500) break;
    await wheel(n, h ? Math.max(200, h.y - 300) : 600); await sleep(700);
  }
  await hookClip(n); await tap(n, 'Copy', { role: 'button', exact: true, after: 900 });
  const t = (await clip(n)) ?? ''; await Bun.write(`${WORK}/diag-${label}.txt`, t); await backTo(n); return t;
};
print('drive helpers loaded');

// Drives the staging clients from any shell (Claude Code has no eval kernel): one long-lived
// Bun process holds the CDP connections. Start each as a background job of the LEAD session:
//   cd <work folder under .planning> && bun add puppeteer-core
//   node web-drive-serve.mjs <that folder> <folder with the web builds>      # serves the app; reads serve-map.json there
//   bun <this file> launcher          # opens the programs the driver asks for, so the Chromes outlive the driver
//   DRIVE_WORK=<that folder, absolute, C:/…> bun <this file>
//     with an emulator also DRIVE_ADB=<…/adb.exe> DRIVE_EMU=<serial>; no default, another project's emulator may be up
// Needs the staging stack (drive-kit §1): the driver reads the accounts' ids from its database at start.
// Then, each "@@ name" block a job, all side by side:
//   bun <this file> run <<'JS'
//   @@ A
//   await open('A'); await openChat('A', users.B); await burst('A', ['hello']);
//   JS
// A block that failed prints "!!" and `run` ends with 1. open('A') starts Chrome A; it stays open.
// Every page takes itself for focused; globalThis.NOFOCUS = { A: true } before open('A') leaves A as it is
// (a page that must be in the background).
// The work folder holds accounts.json (see web-drive-lib.js), serve-map.json, the profiles (drive/<name>) and run.log.
import { appendFileSync } from 'node:fs';
import { createRequire } from 'node:module';
import { AsyncLocalStorage } from 'node:async_hooks';
const mode = process.argv[2];
if (mode === 'run') {
  const blocks = []; for (const l of (await new Response(Bun.stdin.stream()).text()).split('\n')) { const m = l.match(/^@@ ?(.*)$/); if (m) blocks.push([m[1], []]); else if (blocks.length) blocks.at(-1)[1].push(l); }
  const t0 = Date.now();
  const res = await Promise.all(blocks.map(async ([n, c]) => { const r = await fetch('http://127.0.0.1:9777/run', { method: 'POST', body: c.join('\n') }); return `== ${n} (${((Date.now() - t0) / 1000).toFixed(0)} s)\n${(await r.text()).trim()}`; }));
  console.log(res.join('\n')); process.exit(res.some((r) => /^!! /m.test(r)) ? 1 : 0);
}
if (mode === 'launcher') {
  Bun.serve({ hostname: '127.0.0.1', port: 9778, async fetch(r) { const { cmd } = await r.json(); return new Response(String(Bun.spawn(cmd, { stdout: 'ignore', stderr: 'ignore' }).pid)); } });
  console.log('launcher up on 9778'); await new Promise(() => {});
}
const WORKDIR = process.env.DRIVE_WORK; if (!WORKDIR) throw new Error('set DRIVE_WORK');
const puppeteer = createRequire(`${WORKDIR}/package.json`)('puppeteer-core');
const LOG = `${WORKDIR}/run.log`;
const als = new AsyncLocalStorage(); // jobs run side by side, each with its own output
globalThis.print = (...a) => { const out = als.getStore() ?? []; const s = a.map((x) => (typeof x === 'string' ? x : JSON.stringify(x, null, 1))).join(' '); out.push(s); };
const conns = {}; // name -> puppeteer Browser
const pageShim = (page) => new Proxy(page, { get: (t, p) => { const v = t[p]; return typeof v === 'function' ? v.bind(t) : v; } });
globalThis.browser = {
  targets: async ({ app }) => (await (await fetch(`${app}/json/list`)).json()).filter((t) => t.type === 'page').map((t) => ({ url: t.url, target: t.id })),
  open: async ({ name, app, target }) => {
    if (conns[name]) { try { await conns[name].disconnect(); } catch {} }
    const b = await puppeteer.connect({ browserURL: app, defaultViewport: null, protocolTimeout: 180000 });
    conns[name] = b;
    const pages = await b.pages();
    let page = pages.find((p) => p.target()._targetId === target) ?? pages.find((p) => p.url().includes('127.0.0.1:83')) ?? pages[0];
    // the page takes itself for focused; its window is never brought to the front (the PC is in use)
    if (!globalThis.NOFOCUS?.[name]) { const c = await page.createCDPSession(); await c.send('Emulation.setFocusEmulationEnabled', { enabled: true });
      // portrait whatever happens to the window: a wide one shows only the app's "rotate your device" page
      await c.send('Emulation.setDeviceMetricsOverride', { width: 420, height: 921, deviceScaleFactor: 0, mobile: false }); }
    return {
      page,
      run: (fn, { args = [] } = {}) => fn({ page: pageShim(page) }, ...args),
      evaluate: (fn, ...a) => page.evaluate(fn, ...a),
      goto: (url) => page.goto(url, { waitUntil: 'load', timeout: 60000 }),
      clickAt: async (x, y) => { await page.mouse.move(x, y); await page.mouse.down(); await Bun.sleep(60); await page.mouse.up(); },
      screenshot: async (path) => { const b64 = await page.screenshot({ encoding: 'base64', type: 'png' }); await Bun.write(path, Buffer.from(b64, 'base64')); return path; },
    };
  },
  close: async ({ name }) => { if (conns[name]) { await conns[name].disconnect(); delete conns[name]; } },
};
const AsyncFunction = (async () => {}).constructor;
Bun.serve({
  hostname: '127.0.0.1', port: 9777, idleTimeout: 255,
  async fetch(req) {
    if (req.method !== 'POST') return new Response('up\n');
    const code = await req.text(); const out = []; let err = ''; const t0 = Date.now();
    await als.run(out, async () => { try { const r = await new AsyncFunction(code)(); if (r !== undefined) print(r); } catch (e) { err = `\n!! ${e?.stack ?? e}`.slice(0, 1800); } });
    const text = out.join('\n') + err;
    appendFileSync(LOG, `\n#### ${new Date().toISOString()} (${Date.now() - t0} ms)\n${code}\n---- out\n${text}\n`);
    return new Response(text + '\n');
  },
});
globalThis.DRIVE = { work: WORKDIR, accounts: `${WORKDIR}/accounts.json`, adb: process.env.DRIVE_ADB ?? 'adb', emulator: process.env.DRIVE_EMU };
for (const f of ['web-drive-lib.js', 'gate-drive-lib.js']) {
  (0, eval)((await Bun.file(`${import.meta.dir}/${f}`).text()).replace(/^const /gm, 'var '));
  if (f === 'web-drive-lib.js') await setUp();
}
await reattach(); console.log('driver up on 9777, helpers loaded');

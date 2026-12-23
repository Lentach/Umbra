// A web client whose window is REALLY put away: a page the driver is attached to stays "visible" when its window is minimised
// (docs/agents/traps.md), so this detaches, minimises over a raw connection and reads the state there. On top of web-drive-lib.js
// (`ports`, `attach`, `sleep`). In a drive: `(0, eval)(await Bun.file('<this file>').text())`, then `await hideReally('A')` answers
// "hidden", `await rawEval('A', '<expression>')` looks at the page meanwhile, `await showAgain('A')` brings it back and attaches.
globalThis.raw = async (n, kind, calls) => {
  const base = `http://127.0.0.1:${ports[n][0]}`; const url = kind === 'browser' ? (await (await fetch(`${base}/json/version`)).json()).webSocketDebuggerUrl : (await (await fetch(`${base}/json/list`)).json()).find((t) => t.type === 'page' && t.url.includes('127.0.0.1:83')).webSocketDebuggerUrl;
  const ws = new WebSocket(url); await new Promise((r, j) => { ws.onopen = r; ws.onerror = j; }); let id = 0; const wait = {};
  ws.onmessage = (m) => { const d = JSON.parse(m.data); if (d.id) wait[d.id]?.(d.result ?? d.error); };
  const send = (method, params = {}) => new Promise((r) => { wait[++id] = r; ws.send(JSON.stringify({ id, method, params })); });
  try { return await calls(send); } finally { ws.close(); }
};
globalThis.targetOf = async (n) => (await (await fetch(`http://127.0.0.1:${ports[n][0]}/json/list`)).json()).find((t) => t.type === 'page' && t.url.includes('127.0.0.1:83')).id;
globalThis.rawWindow = async (n, windowState) => { const targetId = await targetOf(n); return raw(n, 'browser', async (send) => { const { windowId } = await send('Browser.getWindowForTarget', { targetId }); await send('Browser.setWindowBounds', { windowId, bounds: { windowState } }); }); };
globalThis.rawEval = (n, expression) => raw(n, 'page', async (send) => (await send('Runtime.evaluate', { expression, returnByValue: true })).result?.value);
globalThis.hideReally = async (n) => { try { await browser.close({ name: n }); } catch { /* not attached */ } await sleep(800); await rawWindow(n, 'minimized'); await sleep(1500); return rawEval(n, 'document.visibilityState'); };
globalThis.showAgain = async (n) => { await rawWindow(n, 'normal'); await sleep(1500); const v = await rawEval(n, 'document.visibilityState'); await attach(n); return v; };
print('a really hidden window: helpers ready');

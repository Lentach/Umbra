// A line between ONE device and the staging server, slow or cut on demand. The
// app is not touched: it talks to its usual address, Chrome maps that address
// here (--host-resolver-rules), a phone comes here through `adb reverse`.
//   node slow-line.mjs <listen port> <control port> [target port, 3100]
//   curl 'http://127.0.0.1:<control>/set?rtt=300&hand=2'
//   curl 'http://127.0.0.1:<control>/cut?how=off'     off: every connection breaks at once and new ones are refused (flight mode)
//   curl 'http://127.0.0.1:<control>/cut?how=silent'  silent: nothing passes, nobody is told (a tunnel)
//   curl 'http://127.0.0.1:<control>/cut?how=no'      the line is back
// A connection BEGUN in the tunnel gets through only when its first packet is sent
// again (1, 3, 7, 15, 31 s after it was begun, as on Linux and Android), not the
// moment the line is back.
// rtt: one round trip in ms. hand: round trips a NEW connection costs before its
// first byte goes out (TCP 1, TLS 1.3 1), which this machine does not show.
import net from 'node:net';
import http from 'node:http';

const [port, control, target = 3100] = process.argv.slice(2).map(Number);
const line = { rtt: 0, hand: 2, cut: 'no' };
let backAt = 0;
// What passed the line and when (ms, Date.now()), for a device whose own wire cannot be watched:
// /notes reads them, /notes?clear=1 starts again.
const NOTES = [['acct ready', '42["socketReady"'], ['box up', '40/box,{"sid"'], ['box >subscribe', '/box,', '["subscribe"'], ['box >send', '/box,', '["send"'], ['acct >search', '["searchUsers"'], ['box <msg', '42/box,["msg"']];
let notes = [];
/** The text of a WebSocket piece; what a browser or an app sends is masked. */
function text(piece) {
  const len = piece[1] & 127; const at = 2 + (len === 126 ? 2 : len === 127 ? 8 : 0);
  if (!(piece[1] & 128)) return piece.toString('latin1');
  const mask = piece.subarray(at, at + 4); return Buffer.from(piece.subarray(at + 4, at + 204)).map((b, i) => b ^ mask[i % 4]).toString('latin1');
}
function note(piece) {
  if (!piece || piece.length < 6) return;
  const t = text(piece);
  for (const [name, ...parts] of NOTES) if (parts.every((p) => t.includes(p))) notes.push([Date.now(), name]);
}
const AGAIN = [1, 3, 7, 15, 31, 63].map((s) => s * 1000);
const open = new Set();
let count = 0;

/** Whether [pair] can pass anything now. */
function through(pair) {
  if (line.cut === 'silent') return false;
  if (!pair.begunInTunnel) return true;
  const again = AGAIN.find((ms) => pair.begun + ms >= backAt) ?? Infinity;
  if (Date.now() < pair.begun + again) return false;
  pair.begunInTunnel = false;
  return true;
}

/** Passes [from] on to [to], each piece after half a round trip, in order. */
function pass(pair, from, to, firstWait) {
  let last = 0;
  let first = true;
  const waiting = [];
  let timer = null;
  const pump = () => {
    timer = null;
    while (waiting.length && through(pair)) {
      const wait = waiting[0].due - performance.now();
      if (wait > 0.5) { timer = setTimeout(pump, wait); return; }
      const { piece } = waiting.shift();
      note(piece);
      if (piece) to.write(piece); else to.end();
    }
    if (waiting.length) timer = setTimeout(pump, 50);
  };
  const add = (piece) => {
    const extra = first ? firstWait() : 0;
    first = false;
    last = Math.max(last, performance.now() + extra + line.rtt / 2);
    waiting.push({ piece, due: last });
    if (!timer) timer = setTimeout(pump, 0);
  };
  from.on('data', add);
  from.on('end', () => add(null));
}

net.createServer({ allowHalfOpen: true }, (client) => {
  if (line.cut === 'off') { client.destroy(); return; }
  count++;
  client.setNoDelay(true);
  const server = net.connect({ port: target, host: '127.0.0.1', allowHalfOpen: true });
  server.setNoDelay(true);
  const pair = { client, server, begun: Date.now(), begunInTunnel: line.cut === 'silent' };
  open.add(pair);
  const end = () => { open.delete(pair); client.destroy(); server.destroy(); };
  client.on('error', end).on('close', end);
  server.on('error', end).on('close', end);
  pass(pair, client, server, () => line.hand * line.rtt);
  pass(pair, server, client, () => 0);
}).listen(port, '127.0.0.1');

http.createServer((req, res) => {
  const url = new URL(req.url, 'http://x');
  const q = url.searchParams;
  res.setHeader('content-type', 'application/json');
  if (url.pathname === '/set') for (const k of ['rtt', 'hand']) if (q.has(k)) line[k] = Number(q.get(k));
  if (url.pathname === '/cut') {
    const how = ['off', 'silent', 'no'].find((x) => x === q.get('how'));
    if (!how) { res.statusCode = 400; res.end('"how: off, silent or no"\n'); return; }
    if (line.cut === 'silent' && how === 'no') backAt = Date.now();
    line.cut = how;
    if (line.cut === 'off') for (const { client, server } of [...open]) { client.resetAndDestroy(); server.destroy(); }
  }
  if (url.pathname === '/notes') { const n = notes; if (q.has('clear')) notes = []; res.end(JSON.stringify(n) + '\n'); return; }
  res.setHeader('access-control-allow-origin', '*');
  res.end(JSON.stringify({ ...line, open: open.size, count }) + '\n');
}).listen(control, '127.0.0.1', () => console.log(`line ${port} -> ${target}, control ${control}`));

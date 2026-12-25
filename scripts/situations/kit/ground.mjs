// What the situations stand on: a small server of their own, the pages, a line for each device, one headless browser.
// Everything listens on 127.0.0.1 and ends with the run. The live server cannot be reached from here.
import { execFile } from 'node:child_process';
import { createECDH, createHash, randomBytes } from 'node:crypto';
import { mkdtemp, readFile, rm, writeFile } from 'node:fs/promises';
import http from 'node:http';
import { createRequire } from 'node:module';
import { tmpdir } from 'node:os';
import { extname, join, normalize } from 'node:path';
import { promisify } from 'node:util';
import { Worker } from 'node:worker_threads';

export const sleep = (ms) => new Promise((r) => setTimeout(r, ms));
/** Puts an old mistake back into a finished file: in exactly one place, or it says that the place is gone. */
export function putBack(text, place, old) {
  const found = text.match(new RegExp(place.source, `${place.flags}g`))?.length ?? 0;
  if (found !== 1) throw new Error(`the place of the old mistake is there ${found} times, not once: ${place}`);
  return text.replace(place, old);
}
const docker = async (...a) => (await promisify(execFile)('docker', a, { maxBuffer: 1 << 26 })).stdout.trim();
const [DB, APP, PORT] = ['umbra-situations-db', 'umbra-situations-app', 3190];
/** Stops one of the two and waits until it is gone: `--rm` gives the name free some time after the stop. */
async function takeAway(name) {
  await docker('stop', '-t', '2', name).catch(() => {});
  for (const end = Date.now() + 30_000; await docker('container', 'inspect', name).then(() => true, () => false); await sleep(200)) if (Date.now() > end) throw new Error(`${name} does not go away`);
}
const DEVICES = 12;
/** One round trip of an everyday line, in ms; this PC alone would answer within one. */
export const EVERYDAY = 60;
const at = { page: (i) => 8330 + i, line: (i) => 3330 + i, control: (i) => 3430 + i };
const origin = (i) => `http://127.0.0.1:${at.page(i)}`;

/** Two containers from the staging image; the database lies in memory, the secrets are made here and die here. */
export class Server {
  /** Old mistakes to put back into its own code: [file under dist, place, old]. */
  changes = [];

  constructor(image) {
    this.image = image;
    this.api = `http://127.0.0.1:${PORT}`;
    const push = createECDH('prime256v1'); push.generateKeys();
    const password = randomBytes(24).toString('hex');
    this.env = Object.entries({
      TZ: 'UTC', DB_HOST: '127.0.0.1', DB_PORT: 5432, DB_USER: 'postgres', DB_PASS: password, DB_NAME: 'chatdb', POSTGRES_PASSWORD: password, POSTGRES_DB: 'chatdb',
      JWT_SECRET: randomBytes(48).toString('hex'), ALLOWED_ORIGINS: Array.from({ length: DEVICES }, (_, i) => origin(i + 1)).join(','), MEDIA_DIR: '/app/media', BOX_ENABLED: 'true',
      WEB_PUSH_VAPID_PUBLIC_KEY: push.getPublicKey('base64url'), WEB_PUSH_VAPID_PRIVATE_KEY: push.getPrivateKey('base64url'), WEB_PUSH_VAPID_SUBJECT: 'mailto:admin@example.com',
    }).flatMap(([k, v]) => ['-e', `${k}=${v}`]);
  }

  async #start(mode) {
    await docker('create', '--rm', '--name', APP, '--network', `container:${DB}`, ...this.env, '-e', `NODE_ENV=${mode}`, this.image);
    if (this.changes.length) {
      const folder = await mkdtemp(join(tmpdir(), 'situations-'));
      for (const [i, [file, place, old]] of this.changes.entries()) {
        const here = join(folder, `${i}.js`); await docker('cp', `${APP}:/app/dist/${file}`, here);
        await writeFile(here, putBack(await readFile(here, 'utf8'), place, old)); await docker('cp', here, `${APP}:/app/dist/${file}`);
      }
      await rm(folder, { recursive: true });
    }
    await docker('start', APP);
    for (let i = 0; i < 90; i++) { if (await fetch(`${this.api}/health`).then((r) => r.ok, () => false)) return; await sleep(500); }
    throw new Error(`the server does not answer:\n${await docker('logs', '--tail', '30', APP)}`);
  }

  async up() {
    await docker('run', '-d', '--rm', '--name', DB, '-p', `127.0.0.1:${PORT}:3000`, ...this.env, '--tmpfs', '/var/lib/postgresql/data:rw,size=512m', 'postgres:16-alpine');
    for (let i = 0; i < 60; i++) { if (await docker('exec', DB, 'pg_isready', '-U', 'postgres', '-d', 'chatdb').then(() => true, () => false)) break; await sleep(500); }
    await sleep(1500);
    await this.#start('development'); // makes the tables
    await this.restart(); // and this is how the live one runs
    return (await fetch(`${this.api}/version`)).json();
  }

  /** Also empties the limits: 10 new accounts an hour, 60 `subscribe` in 15 minutes (three for each start of an app). */
  async restart() { await takeAway(APP); await this.#start('production'); }

  sql(query) { return docker('exec', DB, 'psql', '-U', 'postgres', '-d', 'chatdb', '-Atc', query); }

  /** Exactly these two, by name; `--rm` takes them away. */
  async down() { await Promise.all([APP, DB].map(takeAway)); }
}

/** The one string of a bundle that says where its server is. The live address stands in it five times more, for links. */
const HOME = /\(\)\{return"https?:\/\/(?:fireplace\.ignorelist\.com|(?:127\.0\.0\.1|localhost)(?::\d+)?)"\}/g;
const TYPES = { '.html': 'text/html', '.js': 'text/javascript', '.mjs': 'text/javascript', '.json': 'application/json', '.wasm': 'application/wasm', '.png': 'image/png', '.svg': 'image/svg+xml', '.css': 'text/css', '.ttf': 'font/ttf', '.otf': 'font/otf' };

/** A web build as it lies there; only the address of the server is another one when it is handed out. */
export async function bundle(folder) {
  const main = await readFile(join(folder, 'main.dart.js'), 'utf8');
  if (main.match(HOME)?.length !== 1) throw new Error(`${folder}: its server's address is not where it was in every build so far`);
  const { version } = JSON.parse(await readFile(join(folder, 'version.json'), 'utf8'));
  return { folder, main, name: `${version}, main.dart.js ${createHash('sha256').update(main).digest('hex').slice(0, 12)}` };
}

const pages = (build, i) => http.createServer(async (req, res) => {
  const p = normalize(decodeURIComponent(new URL(req.url, 'http://x').pathname)).replace(/^[\\/]+/, '') || 'index.html';
  try {
    const body = p === 'main.dart.js' ? build.main.replace(HOME, `(){return"http://127.0.0.1:${at.line(i)}"}`) : await readFile(join(build.folder, p));
    res.writeHead(200, { 'content-type': TYPES[extname(p)] ?? 'application/octet-stream', 'cache-control': extname(p) === '.html' ? 'no-cache' : 'public, max-age=300' }).end(body);
  } catch { res.writeHead(404).end(); }
});

/** The browser. A device has a seat (a page server and a line that can be slow or cut) and a window with its own storage. */
export class Ground {
  #used = 0; #ends = [];

  async open() {
    const { chromium } = createRequire(new URL('../../smoke/package.json', import.meta.url))('playwright');
    this.browser = await chromium.launch({ channel: 'chrome', args: ['--host-resolver-rules=MAP *.ignorelist.com ~NOTFOUND', '--disable-background-timer-throttling', '--disable-renderer-backgrounding', '--disable-backgrounding-occluded-windows'] });
  }

  async seat(build) {
    const i = ++this.#used; if (i > DEVICES) throw new Error('no more seats');
    const web = pages(build, i); await new Promise((r) => web.listen(at.page(i), '127.0.0.1', r));
    const worker = new Worker(new URL('../../../docs/plans/messaging-refactor-archive/tools/slow-line.mjs', import.meta.url), { argv: [at.line(i), at.control(i), PORT], stdout: true });
    await new Promise((r) => worker.stdout.once('data', r));
    this.#ends.push(() => { web.closeAllConnections(); web.close(); return worker.terminate(); });
    const order = async (what) => { await fetch(`http://127.0.0.1:${at.control(i)}/${what}`); };
    const line = { round: (ms) => order(`set?rtt=${ms}&hand=2`), cut: () => order('cut?how=off'), back: () => order('cut?how=no') };
    await line.round(EVERYDAY); return { url: `${origin(i)}/`, line };
  }

  /** Tall, so that a whole chat and the whole settings page are on the screen. */
  window() { return this.browser.newContext({ locale: 'pl-PL', timezoneId: 'Europe/Warsaw', viewport: { width: 420, height: 1400 } }); }

  async close() { await this.browser?.close(); for (const end of this.#ends) await end(); }
}

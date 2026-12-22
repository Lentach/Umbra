// Serves release web builds for a drive: one origin is one device. Which build an
// origin serves stands in <work>/serve-map.json and is read at every request, so
// a device moves to another build with its next start.
//   node web-drive-serve.mjs <work folder> <folder with the builds>
//   serve-map.json: { "8301": "web-<new>", "8302": "web-<old>", … } (origins: ALLOWED_ORIGINS of .env.staging)
import { createServer } from 'node:http';
import { readFile } from 'node:fs/promises';
import { readFileSync } from 'node:fs';
import { extname, join, normalize } from 'node:path';

const [work, builds] = process.argv.slice(2);
const map = () => JSON.parse(readFileSync(join(work, 'serve-map.json'), 'utf8'));
const types = { '.html': 'text/html', '.js': 'text/javascript', '.mjs': 'text/javascript', '.json': 'application/json', '.wasm': 'application/wasm', '.png': 'image/png', '.svg': 'image/svg+xml', '.css': 'text/css', '.ttf': 'font/ttf', '.otf': 'font/otf', '.zip': 'application/zip' };
for (const port of Object.keys(map())) {
  createServer(async (req, res) => {
    const path = normalize(decodeURIComponent(new URL(req.url, 'http://x').pathname)).replace(/^[\\/]+/, '') || 'index.html';
    if (path === 'nothing-here') { // a page of this origin without the app: a script can run before it starts
      res.writeHead(200, { 'content-type': 'text/html', 'cache-control': 'no-store' });
      return res.end('<!doctype html><title>blank</title>');
    }
    try {
      const body = await readFile(join(builds, map()[port], path));
      res.writeHead(200, { 'content-type': types[extname(path)] ?? 'application/octet-stream', 'cache-control': 'no-store' });
      res.end(body);
    } catch {
      res.writeHead(404).end();
    }
  }).listen(Number(port), '127.0.0.1', () => console.log(`serving ${port}`));
}

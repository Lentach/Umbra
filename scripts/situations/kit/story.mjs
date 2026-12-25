// What every situation begins with (accounts, a friendship, a linked device) and how it says what it saw.
import { randomBytes } from 'node:crypto';
import { mkdirSync, writeFileSync } from 'node:fs';
import { join } from 'node:path';
import { Device, words } from './device.mjs';
import { putBack, sleep } from './ground.mjs';

/** Thrown at the first thing that is wrong when an old mistake is in the build: the rest would say nothing new. */
export class Noticed extends Error {}

export class Story {
  devices = []; results = []; #password = `Kit${randomBytes(9).toString('base64url')}7a`;

  constructor({ ground, server, build, folder, print, back }) { Object.assign(this, { ground, server, build, folder, print, back }); mkdirSync(folder, { recursive: true }); }

  // ---------- Right or wrong ----------
  async keep(device, what) {
    const file = join(this.folder, `${String(this.results.length).padStart(2, '0')}-${what}-${device.name}.png`);
    await device.page.screenshot({ path: file }); return file;
  }
  note(text) { this.print(`         (${text})`); }
  /** [test] gives true, or {ok, note}. When it is not right, a picture of each of [devices] is kept. */
  check(sentence, test, ...devices) { return this.#look(sentence, test, devices); }
  /** The same for something that is known to be wrong, [why] in a few words: it is shown and does not count. Once it is right it counts as wrong, until its mark is gone. */
  known(why, sentence, test, ...devices) { return this.#look(sentence, test, devices, why); }
  async #look(sentence, test, devices, known) {
    let ok = false; let note;
    try { const said = await test(); ok = said === true || said?.ok === true; note = said?.note; } catch (e) { note = e.message; }
    this.results.push({ sentence, ok: known ? !ok : ok, known: !!known && !ok });
    this.print(`  ${known && !ok ? 'known' : known || !ok ? 'WRONG' : 'right'}  ${sentence}${known ? (ok ? ': this is right now, its mark "known" has to go' : `: ${known}`) : ''}${note ? ` (${note})` : ''}`);
    if (!ok) for (const d of devices) { const file = await d.picture(known ? 'known' : 'wrong').catch(() => null); if (file) this.print(`         ${d.name}: ${file}`); }
    if (this.back && !ok && !known) throw new Noticed(sentence);
    return ok;
  }

  /** What the app wrote down by itself, for whoever looks for the cause. */
  async logs() {
    for (const d of this.devices.filter((x) => x.page)) {
      const file = join(this.folder, `log-${d.name}.txt`); const text = await d.log().catch(() => null);
      if (text) { writeFileSync(file, text); this.print(`         ${d.name}: ${file}`); }
    }
  }

  // ---------- People and their devices ----------
  /** New accounts, each with a name that starts with one of [letters]. */
  people(letters) {
    return Promise.all([...letters].map(async (letter) => {
      const name = `${letter}${randomBytes(4).toString('hex')}`;
      const answer = await fetch(`${this.server.api}/auth/register`, { method: 'POST', headers: { 'content-type': 'application/json' }, body: JSON.stringify({ username: name, password: this.#password }) });
      if (!answer.ok) throw new Error(`no new account: ${answer.status} ${await answer.text()}`);
      return { name, password: this.#password, handle: `${name}#${await this.server.sql(`select tag from users where username = '${name}'`)}` };
    }));
  }
  /** A device where [person] is about to sign in; [open] signs in and waits until the app stands open. */
  async device(name, person, { open = true } = {}) {
    const d = await Device.make(name, this.ground, await this.ground.seat(this.build), this); this.devices.push(d);
    await d.open(); await d.signIn(person); if (open) await d.settle(); return d;
  }
  async befriend(one, other) { await one.invite(other.account.handle); await other.accept(); }
  /** [n] more people who invite [person] and then put their phones away for good; six of them at a time. */
  async crowd(n, person) {
    const names = Array.from({ length: n }, (_, i) => `f${String(i).padStart(2, '0')}${randomBytes(3).toString('hex')}`);
    await this.server.sql(`insert into users (username, tag, password) select name, tag, password from users, unnest(array['${names.join("','")}']) as name where username = '${person.name}'`);
    this.seats ??= await Promise.all(Array.from({ length: 6 }, () => this.ground.seat(this.build)));
    await Promise.all(this.seats.map(async (seat) => {
      for (let name; (name = names.shift());) {
        const d = await Device.make(name, this.ground, seat, this);
        await d.open(); await d.signIn({ name, password: person.password }); await d.settle(); await d.invite(person.handle); await sleep(800); await d.context.close();
      }
    }));
    this.crowded = true;
  }
  /** Links [fresh], which stands at its gate, to [first]. Gives back the code each of them showed. */
  async link(first, fresh) {
    await first.devicesPage(); await first.enterLinkCode(await fresh.linkCode());
    const codes = [await first.securityCode(), await fresh.securityCode()];
    if (codes[0] && codes[0] === codes[1]) { await first.tap('linkApprove'); await fresh.settle(40); }
    return codes;
  }

  /** [device] was closed for a day and is opened again. The copy of the contacts, which the app may owe for up to six hours, is with the server by then; it may already owe the next one. */
  async aDayLater(device) {
    const copy = () => this.server.sql(`select rev from contact_backups join users on users.id = "userId" where username = '${device.account.name}'`);
    const before = await copy(); await device.awayFor(24 * 60); await device.open(); await device.settle();
    const owes = () => device.page.evaluate(() => Object.keys(localStorage).some((k) => k.includes('contact_backup_due_')));
    for (const end = Date.now() + 60_000; await copy() === before && await owes(); await sleep(500)) if (Date.now() > end) throw new Error(`${device.name}: a day later the server has no newer copy of the contacts`);
  }

  // ---------- The server ----------
  waiting() { return this.server.sql('select count(*) from box_msgs').then(Number); }
  /** Everything that waits on the server is gone, as after its time; it counts as the server itself does. Call it while only the device that is meant is closed. */
  async letGo() {
    await this.server.sql(`with gone as (delete from box_msgs returning rid), per as (select rid, count(*) as n from gone group by rid),
      queue as (update box_queues q set "msgCount" = q."msgCount" - per.n from per where q.rid = per.rid returning q.rid)
      update box_totals set "msgCount" = "msgCount" - (select count(*) from gone) where id = 1 and exists (select 1 from gone)`);
  }
  /** Whether the server has none of [device]'s queues any more; waits up to [seconds] for it. */
  async nothingLeftOf(device, seconds = 20) {
    if (!device.queues.size) return { ok: false, note: 'it never had one' };
    for (const end = Date.now() + seconds * 1000; ; await sleep(500)) {
      const there = (await this.server.sql(`select translate(encode(rid, 'base64'), '+/=', '-_') from box_queues`)).split('\n');
      const left = there.filter((rid) => device.queues.has(rid)).length;
      if (!left) return true;
      if (Date.now() > end) return { ok: false, note: `${left} of its ${device.queues.size} queues are still there` };
    }
  }
  /** Nobody has a row that was not sent or cannot be read, or a line about changed keys, and the server keeps nothing back. */
  async calm(...devices) {
    for (const d of devices) { const bad = await d.badRows(); if (bad.length) return { ok: false, note: `${d.name}: ${bad.join(', ')}` }; }
    if (this.crowded) return true; // what waits is for phones that are off
    for (let i = 0; i < 20 && await this.waiting(); i++) await sleep(300);
    const n = await this.waiting(); return { ok: n === 0, note: n ? `${n} still wait on the server` : undefined };
  }
}

/** Whether each device shows its texts: both(device, numbers, device, numbers, ...). */
export async function both(...pairs) {
  let note;
  for (let i = 0; i < pairs.length; i += 2) { const seen = await pairs[i].shows(pairs[i + 1]); if (!seen.ok) note ??= `${pairs[i].name} ${seen.note}`; }
  return { ok: !note, note };
}
export { putBack, words };

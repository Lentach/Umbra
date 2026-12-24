// One device with the app in it, and what a person does with it. Eyes and hands go through what the app tells a
// screen reader, words through the app's own text file, by key, so that a changed wording breaks nothing here.
import { readFileSync } from 'node:fs';
import { sleep } from './ground.mjs';

const TEXTS = JSON.parse(readFileSync(new URL('../../../frontend/lib/l10n/app_pl.arb', import.meta.url), 'utf8'));
/** The app's words for [key], up to the first gap in them; of a plural its form for one. */
export function words(key) {
  if (!TEXTS[key]) throw new Error(`the app has no text "${key}" any more`);
  return (TEXTS[key].match(/(?:=1|one)\{([^}]*)\}/)?.[1] ?? TEXTS[key].split('{')[0]).trim();
}
/** Whether a text of the screen holds the app's words for [key], whatever stands in their gaps; of a plural any of its forms. */
function says(key) {
  words(key); // it has to be there
  const forms = [...TEXTS[key].matchAll(/(?:=\d+|one|two|few|many|other)\{((?:[^{}]|\{\w+\})*)\}/g)].map((f) => f[1]);
  const any = new RegExp((forms.length ? forms : [TEXTS[key]]).map((f) => f.split(/\{\w+\}/).map((x) => x.replace(/[.*+?^${}()|[\]\\]/g, '\\$&')).join('.+')).join('|'));
  return (shown) => any.test(shown);
}
const button = (key) => ({ role: 'button', key });
const has = (key) => { const named = says(key); return (all) => all.some((n) => n.role === 'button' && named(n.text)); };
/** Texts of a drive are numbered in the order of sending: "k07 …". */
const NUMBER = /\bk\d\d\b/g;

export class Device {
  /** The queues on the server that are this device's own: only their owner ever names one by its `rid`. */
  queues = new Set();

  constructor(name, { context, url, line }, album) { Object.assign(this, { name, context, url, line, album }); }

  static async make(name, ground, seat, album) {
    const context = await ground.window();
    await context.addInitScript(() => {
      // Linking is offered to an installed app only, and this browser cannot install one.
      const real = window.matchMedia.bind(window);
      window.matchMedia = (q) => (/display-mode:\s*standalone/.test(q) ? real('(min-width: 0px)') : real(q));
      navigator.clipboard.writeText = async (t) => { window.copied = t; };
    });
    return new Device(name, { context, ...seat }, album);
  }

  // ---------- The app as a whole ----------
  /** Opens the app; when it is open already, as a reload does. */
  async open() {
    this.ready = null;
    if (!this.page) {
      this.page = await this.context.newPage();
      const read = ({ payload }) => {
        if (typeof payload !== 'string') return;
        if (payload.startsWith('42["socketReady"')) this.ready ??= Date.now();
        for (const [, rid] of payload.matchAll(/"rid":"([\w-]+)"/g)) this.queues.add(rid);
      };
      this.page.on('websocket', (ws) => ws.on('framereceived', read).on('framesent', read));
    }
    await this.page.goto(this.url, { waitUntil: 'commit' });
  }
  /** The person closes the app. What it keeps in the browser stays. */
  async close() { await this.page?.close(); this.page = null; }
  /** Closed for [minutes] already, as far as the app can tell: its stamps of when it was last connected, and of when the copy of the contact list is due, are made older. */
  async awayFor(minutes) {
    const page = await this.context.newPage(); await page.goto(`${this.url}version.json`);
    const changed = await page.evaluate((ms) => {
      const stamps = Object.keys(localStorage).filter((k) => /_boxsync_v1$|contact_backup_due_\d+$/.test(k));
      for (const k of stamps) localStorage[k] = localStorage[k].replace(/(at\\?":|^)(\d+)/, (_, at, t) => at + (Number(t) - ms));
      return stamps.length;
    }, minutes * 60_000);
    await page.close(); if (!changed) throw new Error(`${this.name}: no stamp of when it was last connected`);
  }

  // ---------- Eyes ----------
  /** Everything the app shows, as a screen reader gets it. */
  nodes() {
    return this.page.evaluate(() => {
      document.querySelector('flt-semantics-placeholder')?.click();
      const out = []; const seen = new Set();
      for (const e of document.querySelectorAll('flt-semantics, flt-semantics input, flt-semantics textarea')) {
        const typed = e.tagName === 'INPUT' || e.tagName === 'TEXTAREA';
        const text = (e.getAttribute('aria-label') ?? (typed ? '' : [...e.childNodes].filter((n) => n.nodeType === 3 || n.tagName === 'SPAN').map((n) => n.textContent).join(' '))).trim().replace(/\s+/g, ' ');
        const r = e.getBoundingClientRect();
        if ((!text && !typed) || r.width < 1 || r.height < 1) continue;
        const key = `${text}${Math.round(r.x)},${Math.round(r.y)}`; if (seen.has(key)) continue; seen.add(key);
        out.push({ role: typed ? 'field' : e.getAttribute('role') ?? 'text', text, x: Math.round(r.x + r.width / 2), y: Math.round(r.y + r.height / 2), w: Math.round(r.width), h: Math.round(r.height) });
      }
      return out;
    }).catch(() => []); // the page is being replaced
  }
  /** Looks until [test] says yes to what is shown, and gives back what it said. */
  async until(test, seconds = 10) {
    for (const end = Date.now() + seconds * 1000; ;) {
      const found = test(await this.nodes()); if (found) return found;
      if (Date.now() > end) return null;
      await sleep(120);
    }
  }
  /** The thing named [what] (a text key, {role, text or key}, or a function that picks it), once it stands still. */
  async find(what, seconds = 10) {
    const { role, key, text = key && words(key) } = typeof what === 'string' ? { key: what } : what; let before;
    const named = key ? says(key) : (shown) => shown.includes(text);
    const pick = typeof what === 'function' ? what : (all) => { const hits = all.filter((n) => (!role || n.role === role) && named(n.text)); return hits.find((n) => n.text === text) ?? hits[0]; };
    return this.until((all) => { const hit = pick(all); const still = hit && before && hit.x === before.x && hit.y === before.y; before = hit; return still ? hit : null; }, seconds);
  }
  sees(text) { return this.nodes().then((all) => all.some((n) => n.text.includes(text))); }
  /** The app's own diagnostic log: this start's part and the one that is kept. Leaves the page the person was on. */
  async log() {
    await this.tab('settings'); await this.tap('privacySafetyTitle');
    const shield = await this.find((all) => all.find((n) => n.role === 'button' && n.text === words('privacySafetyTitle') && n.w < 120));
    await this.page.mouse.move(shield.x, shield.y); await this.page.mouse.down(); await sleep(900); await this.page.mouse.up();
    for (let i = 0; i < 15 && !(await this.until((all) => all.find((n) => n.text === 'Copy' && n.y < 1300), 1)); i++) { await this.page.mouse.wheel(0, 500); }
    await this.tap({ role: 'button', text: 'Copy' }); return this.page.evaluate(() => window.copied);
  }
  async picture(what) { return this.page ? this.album.keep(this, what) : null; }

  // ---------- Hands ----------
  async tap(what, seconds) {
    const n = await this.find(typeof what === 'string' ? button(what) : what, seconds);
    if (!n) throw new Error(`${this.name}: nothing here is called "${typeof what === 'string' ? words(what) : what.text}"`);
    await this.page.mouse.click(n.x, n.y); await sleep(350); return n;
  }
  /** Taps [what] until [then] is true of what is shown. A tap gets lost when the app redraws the thing under the finger; a person taps again, [times] at the most. */
  async go(what, then, times = 3) {
    const name = typeof what === 'string' ? words(what) : what.text;
    for (let i = 1; i <= times; i++) {
      await this.tap(what); if (!(await this.until(then, 4))) continue;
      if (i > 1) this.album.note(`${this.name}: "${name}" had to be tapped ${i} times`); return;
    }
    throw new Error(`${this.name}: ${times === 1 ? 'one tap on ' : ''}"${name}" leads nowhere`);
  }
  /**
   * Writes [text] into the field [which] (-1: the last one), in the place of what stands there. The field is let go
   * of first: one that kept the browser's focus while the app let go of it takes no text. [took] tells from what
   * the app shows that it has the text; without it the browser's own field is asked.
   */
  async write(text, which = -1, took) {
    const inField = () => this.page.evaluate(() => document.activeElement?.value ?? '');
    for (let i = 0; i < 3; i++) {
      await this.page.evaluate(() => document.activeElement?.blur()); await sleep(150);
      const n = await this.find((all) => all.filter((x) => x.role === 'field').at(which)); if (!n) throw new Error(`${this.name}: no field to write in`);
      await this.page.mouse.click(n.x, n.y); await sleep(250);
      if (await inField()) await this.page.keyboard.press('Control+A'); // in an empty message box that key leaves it deaf
      await this.page.keyboard.insertText(text);
      if (took ? await this.until(took, 2) : (await sleep(250), await inField() === text)) return;
    }
    throw new Error(`${this.name}: the field took no text`);
  }
  /** From wherever the person is to one of the three pages with the bar at the bottom. */
  async tab(key) {
    for (let i = 0; i < 6; i++) {
      const all = await this.nodes(); if (all.some((n) => n.role === 'button' && n.text.startsWith(words('settings')))) break;
      const back = all.find((n) => n.role === 'button' && n.text === 'Wstecz');
      if (back) await this.page.mouse.click(back.x, back.y); else await this.page.keyboard.press('Escape');
      await sleep(500);
    }
    await this.tap(key);
  }

  // ---------- Signing in, friends ----------
  atSignIn() { return this.nodes().then((all) => all.some((n) => n.role === 'button' && n.text === words('authLoginButton'))); }
  inside() { return this.nodes().then((all) => all.some((n) => n.role === 'button' && n.text.startsWith(words('settings')))); }
  async signIn(account) {
    if (!(await this.until((all) => all.some((n) => n.role === 'button' && n.text === words('authLoginButton')), 20))) throw new Error(`${this.name}: no page to sign in`);
    this.account = account;
    await this.write(account.name, 0); await this.write(account.password, 1); await this.tap('authLoginButton');
  }
  /** Until the app stands open and asks nothing more; every question it opens with is answered "later". */
  async settle(seconds = 30) {
    let quiet = 0;
    for (const end = Date.now() + seconds * 1000; Date.now() < end; await sleep(400)) {
      const all = await this.nodes(); const later = all.find((n) => n.role === 'button' && n.text === words('recoveryKeyLaterAction'));
      if (later) { await this.page.mouse.click(later.x, later.y); quiet = 0; await sleep(600); continue; }
      quiet = all.some((n) => n.role === 'button' && n.text.startsWith(words('settings'))) ? quiet + 1 : 0;
      if (quiet > 5) return;
    }
    throw new Error(`${this.name}: the app did not open`);
  }
  async invite(handle) {
    await this.tab('contacts'); await this.go('contactNetworkAddSlotSemantic', (all) => all.some((n) => n.role === 'field')); await this.write(handle);
    await this.tap('invitationFindUser'); await this.tap('sendInvitation');
    if (!(await this.until((all) => all.some((n) => n.text.includes(words('invitationWaitingForResponse')) || n.text.includes(words('invitationStatusPending'))), 8))) await sleep(1000);
  }
  /** Accepts an invitation, from wherever the person is. One alone stands open by itself, of several one has to be opened. */
  async accept() {
    const [closed, open] = [has('invitationSemanticIncoming'), has('accept')]; const there = (x) => closed(x) || open(x); let all = await this.nodes();
    if (has('invitationDone')(all)) { await this.tap('invitationDone'); all = await this.nodes(); }
    if (!there(all)) { await this.tab('contacts'); await this.find('contactNetworkPendingRequests', 20); await this.go('contactNetworkPendingRequests', there); }
    if (!(await this.until(open, 1))) await this.go('invitationSemanticIncoming', open);
    await this.go('accept', has('invitationDone'));
  }
  /** How many friends the page of contacts counts. */
  async friends() { await this.tab('contacts'); const n = await this.until((all) => all.find((x) => x.text.startsWith(words('contactNetworkSemantic'))), 8); return Number(n?.text.match(/, (\d+)/)?.[1] ?? 0); }

  async removeFriend(person) {
    await this.chat(person); await this.tap('avatarOpenProfileSemantics'); await this.tap('userCardRemoveContact'); await this.find('removeFriendTitle'); await this.tap('remove');
    await this.until((all) => !all.some((n) => n.text.includes(person.name)), 8);
  }

  // ---------- Chats ----------
  /** Whether the chat list names each of [people]. */
  async lists(people, seconds = 0) { return !!(await this.until((all) => people.every((p) => all.some((n) => n.text.includes(p.name))), seconds)); }
  /** Opens the chat with [person], with ONE tap: until #426 the line about an accepted invitation lay over the first row and took it. A long list is gone through from its top, and the row has to stand clear of the bar at the bottom. */
  async chat(person) {
    await this.tab('chat'); const row = (all) => all.find((n) => n.role === 'button' && n.text.includes(person.name) && n.y < 1300);
    for (let i = 0; i < 12 && !(await this.find(row, i ? 1 : 4)); i++) { await this.page.mouse.move(210, 700); await this.page.mouse.wheel(0, i ? 900 : -9000); }
    await this.go({ role: 'button', text: person.name }, (all) => all.some((n) => n.role === 'field' && n.text.includes(words('chatMessageHint'))), 1);
  }
  /** A text into the open chat; it has to stand there afterwards. */
  async say(text) {
    const send = words('chatComposerSendSemantics');
    await this.write(text, -1, (all) => all.some((n) => n.role === 'button' && n.text.includes(send))); await this.tap('chatComposerSendSemantics');
    if (!(await this.until((all) => all.some((n) => n.role !== 'field' && n.text.includes(text)), 8))) throw new Error(`${this.name}: the text "${text}" does not stand in the own chat`);
  }
  /** The rows of the open chat, from top to bottom: the number a row ends up with (an answer names the text it answers first). */
  async rows() {
    return (await this.nodes()).filter((n) => n.role !== 'field' && n.text.match(NUMBER)).sort((a, b) => a.y - b.y).map((n) => ({ ...n, number: n.text.match(NUMBER).at(-1) }));
  }
  /**
   * Whether the open chat shows exactly [numbers], in this order and each once; what it shows, when it does not.
   * "k03?" may be there or not: a text whose receipt is still on its way goes once more to a device that is new.
   */
  async shows(numbers, seconds = 15) {
    const right = async () => { const shown = (await this.rows()).map((r) => r.number); return { shown, ok: shown.join(' ') === numbers.filter((n) => !n.endsWith('?') || shown.includes(n.slice(0, -1))).map((n) => n.replace('?', '')).join(' ') }; };
    for (const end = Date.now() + seconds * 1000; ;) {
      let seen = await right(); if (seen.ok) { await sleep(700); seen = await right(); if (seen.ok) return seen; } // and it stays so
      if (Date.now() > end) return { ok: false, note: `shows ${seen.shown.join(' ') || 'nothing'}, should show ${numbers.join(' ')}` };
      await sleep(250);
    }
  }
  /** Holds the row [number] until its menu opens, and takes [keys] in it. */
  async act(number, ...keys) {
    const row = (await this.rows()).findLast((r) => r.number === number); if (!row) throw new Error(`${this.name}: no row ${number}`);
    await this.page.mouse.move(70, row.y); await this.page.mouse.down(); await sleep(700); await this.page.mouse.move(210, 130, { steps: 3 }); await this.page.mouse.up();
    for (const key of keys) await this.tap(key);
  }
  /** In the open chat with somebody who has new keys: takes them, as a person does who has compared the numbers. One tap on the calm line, and the page with the numbers where the red bar stands or follows. */
  async takeNewKeys() {
    const gone = (...keys) => this.until((all) => !all.some((n) => keys.some((k) => says(k)(n.text))), 15);
    if (await this.find({ key: 'calmHoldLine' }, 1)) { await this.tap({ key: 'calmHoldLine' }); await gone('calmHoldLine', 'calmHoldChecking'); }
    if (await this.find({ key: 'peerIdentityHeldTimelineRow' }, 3)) { await this.tap({ key: 'peerIdentityHeldTimelineRow' }); await this.tap('peerIdentityMarkVerifiedAction'); await gone('peerIdentityHeldTimelineRow'); }
  }
  /** What nobody should have in the open chat: rows that were not sent or cannot be read, and lines about changed keys. */
  async badRows() { const bad = ['messageRetrySend', 'messageUnreadableOnThisDevice', 'peerIdentityHeldTimelineRow', 'peerIdentityChangedTimelineRow', 'calmHoldLine'].map(says); return (await this.nodes()).filter((n) => bad.some((is) => is(n.text))).map((n) => n.text); }

  // ---------- Devices ----------
  async devicesPage() { await this.tab('settings'); await this.go({ role: 'button', text: words('devices') }, (all) => all.some((n) => n.text === words('devicesExplainer'))); }
  /** Locks the account with twelve words, which linking needs. */
  async allowLinking() {
    await this.devicesPage(); await this.tap('devicesEnableLinking'); await this.tap('devicesEnableLinkingConfirmAction');
    await this.tap('recoveryKeyGenerateAction', 20); await this.tap('recoveryKeyCopyAction', 20);
    const twelve = (await this.page.evaluate(() => window.copied)).trim().split(/\s+/); await this.tap('recoveryKeySavedAction');
    const [question, done] = [words('recoveryKeyConfirmPrompt'), words('devicesLinkADevice')]; let asked;
    for (;;) {
      const next = await this.until((all) => all.find((n) => n.text === done || (n.text.startsWith(question) && n.text !== asked)), 25);
      if (!next) throw new Error(`${this.name}: linking was not turned on`);
      if (next.text === done) return twelve;
      asked = next.text; await this.write(twelve[Number(asked.match(/\d+/)[0]) - 1], 0); await this.tap('recoveryKeyConfirmAction');
    }
  }
  /** At the gate: the twelve words instead of the first device. */
  async restore(twelve) { await this.tap('linkGateRestoreAction', 20); await this.write(twelve.join(' ')); await this.tap('linkGateRestoreAction'); }
  /** The code a new device shows at its gate. */
  async linkCode() { await this.tap('linkNewCopy', 25); return this.page.evaluate(() => window.copied); }
  securityCode() { return this.until((all) => all.find((n) => n.text.startsWith(words('linkSecurityCodeSemantics')))?.text, 25); }
  /** From the page of devices: gives in the code of the new one. */
  async enterLinkCode(code) { await this.tap('devicesLinkADevice'); await this.tap('linkEnterCodeManually'); await this.write(code); await this.tap('linkPrimaryContinue'); }
  /** Removes the only other device, from the page of devices. */
  async removeOther() {
    await this.devicesPage(); await this.tap('devicesRevokeAction', 15); await this.find('devicesRevokeTitle');
    const all = (await this.nodes()).filter((n) => n.role === 'button' && n.text === words('devicesRevokeAction')); const yes = all.at(-1);
    await this.page.mouse.click(yes.x, yes.y);
  }

  // ---------- The lock with a code ----------
  async keypad(seconds = 25) {
    const keys = await this.until((all) => { const k = Object.fromEntries(all.filter((n) => n.role === 'button' && /^\d$/.test(n.text)).map((n) => [n.text, n])); return Object.keys(k).length === 10 && k; }, seconds);
    if (!keys) throw new Error(`${this.name}: no keypad`); return keys;
  }
  /** Types [code] at a person's pace: 0.8 s to look, 0.22 s a digit. */
  async code(code, keys) {
    keys ??= await this.keypad(); await sleep(800);
    for (const digit of code) { await this.page.mouse.click(keys[digit].x, keys[digit].y); await sleep(220); }
  }
  locked() { return this.nodes().then((all) => all.some((n) => n.text.includes(words('passcodeEnterTitle')))); }
  /** The same until the lock is open. [early]: the code was complete before the server had answered. */
  async unlock(code, keys) {
    await this.code(code, keys); const early = !this.ready;
    for (let i = 0; i < 3; i++) {
      if (await this.until((all) => all.length && !all.some((n) => n.text.includes(words('passcodeEnterTitle'))), 3)) return { early };
      // A digit can get lost while the app is busy. One more completes the code, a wrong one empties the row of dots.
      const pad = await this.keypad(); await this.page.mouse.click(pad[code.at(-1)].x, pad[code.at(-1)].y); await sleep(600);
      if (await this.locked()) await this.code(code, pad);
    }
    throw new Error(`${this.name}: the code does not open the lock`);
  }
  /** Locks the app with the padlock over the chat list; the page is replaced. */
  async padlock() { await this.tab('chat'); this.ready = null; await this.tap('passcodeLockNowTooltip'); await sleep(500); }
  async lockWithCode(code) {
    await this.tab('settings'); await this.go('passcodeLock', has('passcodeTurnOn')); await this.tap('passcodeTurnOn');
    await this.code(code); await this.find('passcodeRepeatTitle'); await this.code(code);
    await this.tap({ text: words('passcodeAutoLock') }, 15); await this.tap({ text: words('passcodeAutoLockHour') });
  }
}

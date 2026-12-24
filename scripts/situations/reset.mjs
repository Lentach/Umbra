// The phone and the twelve words are gone. The person asks for new keys, waits six hours, and goes on with their friends.
import { both, putBack, words } from './kit/story.mjs';

export const title = 'all keys are lost: new ones after the waiting time';
export const oldMistake = {
  what: '4212d169 undone: the waiting time ends and nothing happens',
  put: (main) => putBack(putBack(main, /(if\(\w\.l\(\w,"completed"\)\)\{\w\.\w+=null\n\w\.\w+=!0\n\w\.\w+\(\)\n\w\.\w+\(\)\n)\w\.\w+\(\)\}/, '$1}'), /(\w\.l\(\w\.x\(\w,"status"\),)"completed"\)/, '$1"(not read then)")'),
};

export async function play(s) {
  const [ann, ben, cid] = await s.people('abc');
  const [a0, b] = await Promise.all([s.device('a0', ann), s.device('b', ben)]);
  await s.befriend(a0, b); await Promise.all([a0.chat(ben), b.chat(ann)]); await b.say('k01 from b'); await a0.shows(['k01']); await a0.say('k02 from the old phone'); await b.shows(['k01', 'k02']);
  await a0.allowLinking(); await a0.close(); await a0.awayFor(24 * 60); await a0.open(); await a0.settle();
  await a0.page.waitForFunction(() => !Object.keys(localStorage).some((k) => k.includes('contact_backup_due_')), null, { timeout: 60_000 }); await a0.close();

  const a1 = await s.device('a1', ann, { open: false }); await a1.tap('identityResetStartAction', 20); await a1.tap('recoveryPhraseNoneAction');
  await s.check('the gate says that the reset has begun and how long it takes', async () => { const n = await a1.until((all) => all.find((x) => x.text.startsWith(words('linkGateResetPendingBody'))), 15); return { ok: /[56] godzin/.test(n?.text ?? ''), note: n?.text }; }, a1);
  await a1.close(); await a1.open();
  await s.check('and still says so after a new start', () => a1.find('linkGateResetPendingTitle', 20).then(Boolean), a1);
  await s.server.sql(`update identity_reset_requests set "deadlineAt" = now() - interval '1 minute' where status = 'pending'`);
  await s.check('when the time is over the app opens by itself', () => a1.settle(100).then(() => true), a1);
  await s.check('and knows the friend', () => a1.lists([ben], 20), a1);
  await a1.chat(ben);
  await s.known('see the plan', 'the old friend', async () => { await b.say('k03 to the new keys'); await a1.say('k04 from the new keys'); return both(a1, ['k03', 'k04'], b, ['k01', 'k02', 'k03', 'k04']); }, a1, b);
  await a1.removeFriend(ben); await b.tab('chat'); if (await b.lists([ann], 2)) await b.removeFriend(ann);
  await s.check('removed and invited again, the old friend and the new keys write to each other', async () => { await s.befriend(a1, b); await Promise.all([a1.chat(ben), b.chat(ann)]); await b.say('k05 friends again'); await a1.shows(['k05']); await a1.say('k06 answer'); return both(a1, ['k05', 'k06'], b, ['k05', 'k06']); }, a1, b);
  const c = await s.device('c', cid);
  await s.check('somebody new can be invited, and both write', async () => { await s.befriend(a1, c); await Promise.all([a1.chat(cid), c.chat(ann)]); await a1.say('k07 to c'); await c.shows(['k07']); await c.say('k08 from c'); return both(a1, ['k07', 'k08'], c, ['k07', 'k08']); }, a1, c);
  await a1.open(); await a1.settle(); await a1.chat(ben);
  await s.check('after a new start everything is still there', () => a1.shows(['k05', 'k06']), a1);
  await a0.open();
  await s.check('the old phone, found again, is signed out', async () => !!(await a0.until((all) => all.some((n) => n.role === 'button' && n.text === words('authLoginButton')), 20)), a0);
  await s.check('nobody has an unsent or unreadable row, and nothing is left on the server', () => s.calm(a1, b, c), a1, b, c);
}

// The account has friends and chats, the person links a second device, and closes one of the two for a while.
import { both, putBack, words } from './kit/story.mjs';

export const title = 'a second device is linked';
export const oldMistake = {
  what: '955d6baf undone: the first device lets the new one in before it has written down the friend made a minute ago',
  put: (main) => putBack(main, /(\w=)\w!=null(\?3:4\nbreak\ncase 3:[^]{0,200}?"LINK_BACKUP_FLUSH_FAILED")/, '$1!1$2'),
};

export async function play(s) {
  const [ann, ben, cid, dan, eve] = await s.people('abcde');
  const [a1, b] = await Promise.all([s.device('a1', ann), s.device('b', ben)]);
  await s.befriend(a1, b); await Promise.all([a1.chat(ben), b.chat(ann)]);
  await b.say('k01 from b, before the second device'); await a1.shows(['k01']); await a1.say('k02 from a1');
  await a1.allowLinking();
  const c = await s.device('c', cid); await s.befriend(a1, c); await c.chat(ann);

  // Linked right after a new friend, while a text comes in.
  const a2 = await s.device('a2', ann, { open: false }); let flashed = false;
  await a2.until((all) => { flashed ||= all.some((n) => n.text.startsWith(words('settings'))); return all.some((n) => n.text === words('linkGateTitle')); }, 20);
  await s.check('on the way to its gate it never shows an app without chats', () => !flashed, a2);
  await b.say('k03 while a2 waits at its gate');
  const [one, other] = await s.link(a1, a2);
  await s.check('both devices show the same security code', () => ({ ok: !!one && one === other, note: one === other ? undefined : `${one} / ${other}` }), a1, a2);
  await s.check('the new device knows both friends, also the one made a minute ago', () => a2.lists([ben, cid], 10), a1, a2);
  await a1.chat(ben); await s.check('the text that came during the linking is on the first device', () => a1.shows(['k01', 'k02', 'k03']), a1);

  // Everybody writes to everybody.
  await a2.chat(ben); await b.say('k04 from b, after the linking');
  await s.check("a friend's text is on both devices", () => both(a1, ['k01', 'k02', 'k03', 'k04'], a2, ['k03?', 'k04']), a1, a2);
  await a2.say('k05 from a2'); await a1.shows(['k01', 'k02', 'k03', 'k04', 'k05']); await a1.say('k06 from a1');
  await s.check('the friend has the texts of both devices, once and in order', () => b.shows(['k01', 'k02', 'k03', 'k04', 'k05', 'k06']), b);
  await s.check('each device has what the other one wrote', () => both(a1, ['k01', 'k02', 'k03', 'k04', 'k05', 'k06'], a2, ['k03?', 'k04', 'k05', 'k06']), a1, a2);
  await a2.chat(cid); await c.say('k07 from c'); await a2.shows(['k07']); await a2.say('k08 from a2 to c');
  await s.check('the new friend and the new device write to each other', () => both(c, ['k07', 'k08'], a2, ['k07', 'k08']), c, a2);
  await c.close();

  // A new friend, made on one device while the other one is open.
  const d = await s.device('d', dan); await d.invite(ann.handle);
  await a2.tab('contacts'); await s.check('an invitation shows on the second device too', () => a2.find('contactNetworkPendingRequests', 10).then(Boolean), a2);
  await a1.accept();
  await s.check('accepted on the first device it is gone from the second one, and the friend is there', async () => !!(await a2.until((all) => !all.some((n) => n.text.includes(words('contactNetworkPendingRequests'))) && all.some((n) => n.text.includes(dan.name)), 10)), a2, a1);
  await d.chat(ann); await d.say('k09 from d'); await a2.chat(dan);
  await s.check("and the friend's text is on both", async () => { await a1.chat(dan); return both(a1, ['k09'], a2, ['k09']); }, a1, a2);
  await d.close();

  // Closed for a moment: what came meanwhile waits on the server.
  await a2.close();
  await b.say('k10 is written anew'); await b.say('k11 is deleted'); await a1.chat(ben); await a1.say('k12 from a1');
  await b.act('k10', 'messageActionEdit'); await b.write('k10 has new words'); await b.tap('chatComposerSendSemantics');
  await b.act('k11', 'messageActionDelete'); await b.tap('messageDeleteForEveryone');
  const e = await s.device('e', eve); await s.befriend(a1, e); await e.chat(ann); await e.say('k13 from e, a friend a2 has not met');
  await a2.open(); await a2.settle();
  await s.check('after a moment away it knows the friend made meanwhile', () => a2.lists([ben, cid, dan, eve], 10), a2);
  await a2.chat(ben);
  await s.check('and has every text once and in order, without the deleted one', () => a2.shows(['k03?', 'k04', 'k05', 'k06', 'k10', 'k12']), a2);
  await s.check('and the new words of the one that was written anew', () => a2.sees('k10 has new words'), a2);
  await a2.chat(eve); await s.check("and the new friend's text", () => a2.shows(['k13']), a2);
  await e.close();

  // Closed for long, and the server has let go of what waited: the other device has to help.
  await a2.close(); await a1.chat(ben); await b.say('k14 only a1 gets this'); await a1.shows(['k01', 'k02', 'k03', 'k04', 'k05', 'k06', 'k10', 'k12', 'k14']); await a1.say('k15 from a1');
  const all = ['k01', 'k02', 'k03', 'k04', 'k05', 'k06', 'k10', 'k12', 'k14', 'k15']; await b.shows(all); await s.letGo();
  await a2.awayFor(12); await a2.open(); await a2.settle(); await a2.chat(ben);
  await s.check('after long away the first device brings the second one what it missed', () => a2.shows(all, 30), a2, a1);
  await a1.close(); await b.say('k16 only a2 gets this'); await a2.shows([...all, 'k16']); await a2.say('k17 from a2'); all.push('k16', 'k17'); await b.shows(all); await s.letGo();
  await a1.awayFor(12); await a1.open(); await a1.settle(); await a1.chat(ben);
  await s.check('and the second one the first', () => a1.shows(all, 30), a1, a2);
  await b.say('k18 to both again'); all.push('k18');
  await s.check('and the next text is on both', () => both(a1, all, a2, all), a1, a2);
  await s.check('nobody has an unsent or unreadable row or a line about changed keys, and nothing is left on the server', () => s.calm(a1, a2, b), a1, a2, b);
}

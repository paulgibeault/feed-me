#!/usr/bin/env node
// Home and sending an article to someone at home (#67): index.html in WebKit pages ("devices", each its own storage)
// with a stubbed window.native (caps 'auth', a fixed access token for one of the mock's users), against
// ios/scripts/mock_ha.py: its todo.home_feed list (missing until an admin's Feed Me makes it), person entities, notify
// services and call log. The owner u1 is an admin; Ben u2 and Sam u3 aren't. Sam's phone has no notify service.
//
//   npm run check:home   (or NODE_PATH=<a node_modules with playwright> node scripts/check-home.mjs)
//   HA_PORT=8234 (the mock's port)   HOME_FEED=~/work/home-feed (the Home Feed project, for the copy check)
//
// Exits non-zero if a check fails.
import { createRequire } from 'node:module';
import { readFileSync, existsSync } from 'node:fs';
import { spawn } from 'node:child_process';
import { fileURLToPath } from 'node:url';
import { homedir } from 'node:os';
import { gunzipSync } from 'node:zlib';
import { dirname, join, resolve, extname } from 'node:path';

const require = createRequire(import.meta.url);
const { webkit } = require('playwright');
const here = dirname(fileURLToPath(import.meta.url)), root = resolve(here, '..');
const t0 = Date.now();
const PORT = +process.env.HA_PORT || 8234;
const HA = `http://127.0.0.1:${PORT}`;
const APP = 'http://feedme.test';
const mockProc = spawn('python3', [join(root, 'ios/scripts/mock_ha.py'), String(PORT)], { stdio: ['ignore', 'ignore', 'inherit'] });

const rows = []; let failed = 0;
const check = (name, ok, extra = '') => {
  rows.push({ name, kind: ok ? 'pass' : 'FAIL' }); if (!ok) failed++;
  console.log(`${ok ? 'ok   ' : 'FAIL '} ${name}${extra ? ' — ' + extra : ''}`);
};

const mock = {
  async reset(body = {}) { await fetch(HA + '/mock/reset', { method: 'POST', body: JSON.stringify(body) }); },
  async config(q) { return (await fetch(HA + '/mock/config?' + new URLSearchParams(q))).json(); },
  async state() { return (await fetch(HA + '/mock/state')).json(); },
  // a user's star records, from #58's bucket keys (feed_me.s.*, gzipped)
  async stars(user) {
    const keys = await (await fetch(`${HA}/mock/keys?user=${user}`)).json(), out = {};
    for (const k of Object.keys(keys).filter(k => k.startsWith('feed_me.s.'))) {
      const v = (await (await fetch(`${HA}/mock/keys?user=${user}&key=${encodeURIComponent(k)}`)).json()).value;
      if (v) Object.assign(out, JSON.parse(gunzipSync(Buffer.from(v.z, 'base64'))));
    }
    return out;
  },
};
const feed = (id, title) => ({ id, url: `https://example.com/${id}.xml`, title, folder: '', siteUrl: '', at: 1000, fat: 1000, pat: 0, prat: 0 });
const profile = feeds => ({ v: 1, at: 1000, feeds, gone: {}, stars: {} });
const people = () => ({ u1: profile([feed('f1', 'Owner feed')]), u2: profile([feed('b1', 'Ben feed')]), u3: profile([feed('s1', 'Sam feed')]) });
const waitFor = async (fn, ms, step = 100) => { const end = Date.now() + ms; for (;;) { const v = await fn(); if (v || Date.now() > end) return v; await new Promise(r => setTimeout(r, step)); } };
const sleep = ms => new Promise(r => setTimeout(r, ms));

// --- the stubbed app: the auth bridge, plus ha.createHomeFeed, which the test runs as Auth.swift does (REST, as the user)
function stub(def) {
  window.native = {
    caps: ['auth'],
    get ha() { return def.ha; },
    async call(m, a = {}) {
      if (m === 'auth.state') return { signedIn: true, ha: def.ha };
      if (m === 'auth.token' || m === 'auth.signIn') return { access_token: 'tok-' + def.user, expires: Date.now() + 3600e3 };
      if (m === 'auth.signOut') return {};
      if (m === 'ha.createHomeFeed') return window.__createHome('tok-' + def.user);
      throw new Error('Unknown method ' + m);
    },
    on() {},
  };
  window.T = {
    art(id, feedId, extra = {}) {
      const a = { id, feedId, title: 'Article ' + id, link: 'https://example.com/a/' + id, author: '', date: Date.now() - 6e4, raw: '',
        html: '<p>Body of ' + id + '</p><ul><li>one</li><li>two</li></ul>', text: 'Body of ' + id, read: false, starred: false, added: Date.now(), lastSeen: Date.now(), ...extra };
      S.articles.set(id, a); invalidateDups(); markDirty(a); return id;
    },
    // Home now, as a refresh does; what it shows
    async home() {
      await refreshHome().catch(e => { HOME.error = e.message; });
      return { error: HOME.error, items: [...S.articles.values()].filter(a => a.feedId === 'home').map(a => ({ id: a.id, title: a.title, author: a.author, link: a.link, html: a.html, read: a.read, starred: a.starred, home: a.home })) };
    },
  };
}

let browser;
const devices = [];
async function device(name, user) {
  const ctx = await browser.newContext({ viewport: { width: 390, height: 844 }, isMobile: true, hasTouch: true });
  await ctx.route('**/*', route => {
    const u = new URL(route.request().url());
    if (u.origin === APP) {
      const f = join(root, decodeURIComponent(u.pathname));
      if (!f.startsWith(root) || !existsSync(f) || u.pathname === '/') return route.fulfill({ status: 404, body: '' });
      const type = { '.html': 'text/html', '.js': 'text/javascript', '.css': 'text/css', '.svg': 'image/svg+xml' }[extname(f)] || 'application/octet-stream';
      return route.fulfill({ status: 200, contentType: type, body: readFileSync(f) });
    }
    if (u.origin === HA) return route.continue();
    return route.abort();
  });
  // Auth.swift's createHomeFeed: the Local To-do config flow, "Home Feed", with the user's own token
  await ctx.exposeFunction('__createHome', async token => {
    const post = async (path, body) => {
      const r = await fetch(HA + path, { method: 'POST', headers: { Authorization: 'Bearer ' + token, 'Content-Type': 'application/json' }, body: JSON.stringify(body) });
      if (r.status !== 200) throw new Error(r.status === 401 ? 'Only a Home Assistant admin can set up Home' : `Home Assistant answered ${r.status}`);
      return r.json();
    };
    const flow = await post('/api/config/config_entries/flow', { handler: 'local_todo' });
    return (await post(`/api/config/config_entries/flow/${flow.flow_id}`, { todo_list_name: 'Home Feed' })).type === 'create_entry';
  });
  await ctx.addInitScript(stub, { ha: HA, user });
  const page = await ctx.newPage();
  const errors = []; page.on('pageerror', e => errors.push(e.message));
  const d = {
    name, ctx, page, errors,
    ev: (fn, arg) => page.evaluate(fn, arg),
    home: () => page.evaluate(() => T.home()),
    close: () => ctx.close(),
  };
  devices.push(d);
  await page.goto(APP + '/index.html');
  await page.waitForFunction(() => typeof S !== 'undefined' && S.ready && !AC.busy && (AC.last || AC.err || AC.welcome), null, { timeout: 10000 });
  return d;
}
async function scenario(name, fn) {
  const s = Date.now();
  console.log(`\n# ${name}`);
  try { await fn(); } catch (e) { check(`${name}: ran to the end`, false, e.message.split('\n')[0]); }
  for (const d of devices.splice(0)) { if (d.errors.length) check(`${name}: no page errors on ${d.name}`, false, d.errors.join(' | ')); await d.close().catch(() => {}); }
  console.log(`  (${((Date.now() - s) / 1000).toFixed(1)}s)`);
}

// Events as a publisher (home-feed.js) writes them: through the page's own copy (HF).
const items = (d, evs) => d.ev(evs => evs.map(([ev, src, extra]) => ({ uid: 'i-' + ev.key, status: 'needs_action', ...HF.encode(HF.normalize(ev, src)), ...extra })), evs);
// a send, through the reader's "Send to…" button and the people sheet, as the person taps it
async function sendViaUi(d, artId, uid) {
  await d.ev(id => selectArticle(id), artId);
  await d.page.click('#rbody [data-act="send"]');
  await d.page.waitForSelector(`#sd-list [data-uid="${uid}"]`, { timeout: 8000 });
  await d.page.click(`#sd-list [data-uid="${uid}"]`);
  return waitFor(() => d.ev(() => !homeFlushing && !lsGet(HOME_OUT, []).length), 8000);
}
const shares = async () => (await mock.state()).todo?.map(it => ({ ...it, ev: JSON.parse(it.description.slice(it.description.indexOf('<!--home-feed ') + 14, it.description.lastIndexOf(' -->'))) })) || [];
const calls = async (q = {}) => (await mock.state()).calls.filter(c => Object.entries(q).every(([k, v]) => c[k] === v));

try {
  for (let i = 0; i < 50; i++) { try { await mock.state(); break; } catch { await sleep(100); } }
  browser = await webkit.launch();

  // --- the copy of home-feed.js in app.js is the project's ---
  {
    const src = join(process.env.HOME_FEED || join(homedir(), 'work/home-feed'), 'home-feed.js');
    const html = readFileSync(join(root, 'app.js'), 'utf8');
    const copy = /\/\/ ---- home-feed\.js \(copied; don't edit here\) ----\n([\s\S]*?)\n\/\/ ---- end of home-feed\.js ----/.exec(html)?.[1];
    if (!existsSync(src)) console.log(`skip  the copy of home-feed.js matches the Home Feed project's (${src} isn't on this machine)`);
    else {
      // the copy is indented two spaces (inside HF) and has no exports
      const norm = (s, indented) => s.split('\n').map(l => (indented ? l.replace(/^ {2}/, '') : l).replace(/^export /, '').trimEnd()).join('\n').trim();
      check('the copy of home-feed.js in app.js is the Home Feed project\'s, as is', !!copy && norm(copy, true) === norm(readFileSync(src, 'utf8'), false));
    }
  }

  await scenario('Home appears; the first admin makes the list', async () => {
    await mock.reset({ users: people() });
    const ben = await device('Ben', 'u2');
    await waitFor(() => ben.ev(() => !!HOME.error), 8000);
    const b = await ben.ev(() => ({ row: !!$('#nav [data-id="home"]'), err: HOME.error }));
    const st = await mock.state();
    check('Home is in the drawer for someone signed in', b.row);
    check('a non-admin doesn\'t make the list (and says it starts when an admin opens Feed Me)', st.todo === null && /admin/.test(b.err), b.err);
    check('…and doesn\'t try to', !st.log.some(l => /config_entries/.test(l)));
    const own = await device('owner', 'u1');
    const made = await waitFor(async () => (await mock.state()).todo !== null && own.ev(() => !!HOME.lastFetched), 10000);
    check('the owner\'s (an admin\'s) Feed Me makes the Home Feed list', !!made);
    check('…through the Local To-do config flow, named "Home Feed"', (await mock.state()).log.some(l => /config_entries\/flow\/f1 .*"todo_list_name": "Home Feed"/.test(l)));
    const o = await own.ev(() => ({ inMap: S.feedMap.has('home'), inFeeds: S.feeds.some(f => f.id === 'home'), err: HOME.error }));
    check('Home is a built-in feed: in the map, never in the subscriptions', o.inMap && !o.inFeeds, o.err);
    await own.ev(() => { removeFeed('home'); return T.home(); });
    check('Home can\'t be unsubscribed', await own.ev(() => S.feedMap.has('home')));
    await own.ev(() => sync()); await own.ev(async () => { while (AC.busy) await AC.busy; });
    const doc = (await mock.state()).users.u1;
    check('Home is never synced', !doc.feeds.some(f => f.id === 'home' || /home_feed/.test(f.url)));
  });

  await scenario('publishing, the to filter, sanitizing, actions and tidying', async () => {
    await mock.reset({ users: people(), todo: [] });
    const own = await device('owner', 'u1');
    const now = Date.now(), plants = { id: 'house-plants', name: 'House Plants', icon: '🪴' };
    const list = await items(own, [
      [{ key: 'all', title: 'For everyone', body: '- Fern · Kitchen\n- Jade · Office', by: 'Rachel' }, plants],
      [{ key: 'ben', title: 'For Ben only', to: ['u2'] }, plants],
      [{ key: 'own', title: 'For Test Person, by name', to: ['test person'] }, plants],
      [{ key: 'old', title: 'Long over', t: now - 30 * 864e5, until: now - 2 * 36e5 }, plants],
      [{ key: 'done', title: 'Ticked off' }, plants, { status: 'completed' }],
      [{ key: 'later', title: 'Not yet', from: now + 36e5 }, plants],
      [{ key: 'xss', title: 'Hostile <img src=x onerror=alert(1)>', body: '<script>alert(1)</script><img src=x onerror="window.__pwned=1">',
        link: 'javascript:alert(1)', image: 'javascript:alert(2)',
        actions: [{ label: 'Bad link', url: 'javascript:alert(3)' }, { label: 'Close the garage', call: { domain: 'cover', service: 'close_cover', target: { entity_id: 'cover.garage' } } },
          { label: 'Open the app', url: '/local/house-plants/index.html#water' }] }, plants],
    ]);
    list.push({ uid: 'hand-1', summary: 'Buy milk', status: 'needs_action' });
    await mock.reset({ users: people(), todo: list });
    await sleep(300); // the reset closed the page's socket
    await own.ev(() => { homePruned = 0; }); // tidying is at most hourly, and the page tidied the empty list as it opened
    const h = await own.home(), titles = h.items.map(a => a.title).sort();
    check('the owner sees what\'s for everyone, for them by name, and a note typed in HA', ['🪴 For everyone', '🪴 For Test Person, by name', 'Buy milk'].every(t => titles.includes(t)), titles.join(' | '));
    check('…not what\'s for Ben only, nor what\'s over, ticked off or not yet', !titles.some(t => /Ben only|Long over|Ticked off|Not yet/.test(t)), h.error);
    const all = h.items.find(a => /For everyone/.test(a.title));
    check('an event\'s body: "- " lines become a list; the source and person show', /<ul><li>Fern · Kitchen<\/li><li>Jade · Office<\/li><\/ul>/.test(all.html) && all.author === 'House Plants · Rachel', all.author);
    const x = h.items.find(a => /Hostile/.test(a.title));
    check('event text is text: no markup gets through sanitize()', !/<img|<script/i.test(x.html) && /&lt;script&gt;/.test(x.html), x.html);
    check('javascript: links and pictures are dropped', x.link === '' && !x.home.actions.some(a => /javascript/i.test(a.url || '')));
    check('a relative link goes to Home Assistant, not this page', x.home.actions.some(a => a.url === HA + '/local/house-plants/index.html#water'));
    await own.ev(id => selectArticle(id), x.id); await sleep(200);
    check('the reader shows the event\'s buttons, and no script ran', await own.ev(() => !!$('#rbody [data-act="haction"]') && !window.__pwned));
    const calls0 = (await calls({ domain: 'cover' })).length;
    await own.page.click('#rbody [data-act="haction"][data-i="0"]');
    await own.page.waitForSelector('#dlg-confirm[open]', { timeout: 3000 });
    const body = await own.ev(() => $('#cf-body').textContent);
    check('a call button asks first, saying what it runs', /cover\.close_cover on cover\.garage/.test(body) && /as you/.test(body), body);
    await own.page.click('#cf-cancel'); await sleep(300);
    check('…and Cancel runs nothing', (await calls({ domain: 'cover' })).length === calls0);
    await own.page.click('#rbody [data-act="haction"][data-i="0"]');
    await own.page.waitForSelector('#dlg-confirm[open]'); await own.page.click('#cf-ok');
    const ran = await waitFor(async () => (await calls({ domain: 'cover', service: 'close_cover' }))[0], 3000);
    check('…and once confirmed, runs as the person who tapped it', ran?.user === 'u1' && ran.target.entity_id === 'cover.garage', JSON.stringify(ran));
    const rm = (await calls({ domain: 'todo', service: 'remove_item' }))[0];
    check('tidying removes what\'s over and what\'s ticked off, nothing else', !!rm && JSON.stringify([...rm.data.item].sort()) === JSON.stringify(['i-done', 'i-old']), JSON.stringify(rm?.data));
    check('…and the list keeps the rest (and the note typed in HA)', (await mock.state()).todo.length === list.length - 2);
    const ben = await device('Ben', 'u2');
    const bt = (await ben.home()).items.map(a => a.title);
    check('Ben sees his own and everyone\'s, not the owner\'s', bt.includes('🪴 For Ben only') && bt.includes('🪴 For everyone') && !bt.some(t => /Test Person/.test(t)), bt.join(' | '));
  });

  await scenario('the owner sends to Ben, Ben (not an admin) sends back', async () => {
    await mock.reset({ users: people(), todo: [] });
    const [own, ben, sam] = [await device('owner', 'u1'), await device('Ben', 'u2'), await device('Sam', 'u3')];
    await own.ev(() => T.art('a1', 'f1', { title: 'Owner\'s pick', image: 'https://example.com/a1.jpg' }));
    check('the owner\'s send goes out', await sendViaUi(own, 'a1', 'u2'));
    const ppl = await own.ev(() => lsGet(HOME_PEOPLE, []).map(p => p.name).join(','));
    check('the people to send to: the household\'s person entities with an account, but you', ppl === 'Ben,Sam', ppl);
    const [s1] = await shares();
    check('it\'s an activity event for Ben alone, by the owner, from Feed Me', s1 && s1.ev.src === 'feed-me' && s1.ev.kind === 'activity' && JSON.stringify(s1.ev.to) === '["u2"]' && s1.ev.by === 'Test Person', JSON.stringify(s1?.ev));
    check('…with the title, link, picture and text', s1.ev.title === 'Owner\'s pick' && s1.ev.link === 'https://example.com/a/a1' && s1.ev.image === 'https://example.com/a1.jpg' && /^Body of a1\n\n- one\n- two$/.test(s1.ev.body), JSON.stringify(s1.ev.body));
    check('…and HA\'s to-do card reads it', s1.summary === 'Owner\'s pick' && s1.description.startsWith('Owner feed · Test Person'));
    const n1 = await calls({ domain: 'notify' });
    check('Ben\'s phone gets an alert: notify.mobile_app_bens_iphone, from his person entity', n1.length === 1 && n1[0].service === 'mobile_app_bens_iphone' && n1[0].user === 'u1' && /Test Person/.test(n1[0].data.title) && n1[0].data.message === 'Owner\'s pick', JSON.stringify(n1));
    const bh = await ben.home(), got = bh.items.find(a => a.title === 'Owner\'s pick');
    check('Ben sees it in Home, from the owner', !!got && /Shared by Test Person/.test(got.author) && !got.read, JSON.stringify(got?.author));
    check('…and it reads like an article: its text, and a Read on button', await ben.ev(async id => { selectArticle(id); await new Promise(r => setTimeout(r, 200)); return /Body of a1/.test($('#rbody .content').textContent) && /Read on/.test($('#rbody .row2').textContent); }, got?.id));
    check('the owner doesn\'t see it in their Home', !(await own.home()).items.some(a => a.title === 'Owner\'s pick'));
    check('nor does Sam', !(await sam.home()).items.some(a => a.title === 'Owner\'s pick'));
    // Ben stars it with the reader's star button: the usual star path (#58's buckets), so it follows him to his other devices
    await ben.ev(async id => { selectArticle(id); await new Promise(r => setTimeout(r, 100)); $('#btn-star').click(); clearTimeout(syncTimer); syncTimer = null; do { await sync(); } while (AC.busy); }, got.id);
    const st = (await mock.stars('u2'))[got.id];
    check('Ben can star it: it\'s in his starred list in HA, with its text', st?.on === 1 && /Body of a1/.test(st.a?.html || st.a?.text || ''), JSON.stringify(st)?.slice(0, 160));
    check('…kept on his phone as any star is ({ on, at })', await ben.ev(id => Object.keys(lsGet('feedme.stars', {})[id] || {}).join() === 'on,at', got.id));
    // and back
    await ben.ev(() => T.art('b2', 'b1', { title: 'Ben\'s reply' }));
    check('Ben (not an admin) can send', await sendViaUi(ben, 'b2', 'u1'));
    const s2 = (await shares()).find(s => s.ev.title === 'Ben\'s reply');
    check('…it\'s on the list, for the owner, by Ben', s2 && JSON.stringify(s2.ev.to) === '["u1"]' && s2.ev.by === 'Ben' && (await calls({ user: 'u2', service: 'add_item' })).length === 1);
    const n2 = await calls({ domain: 'notify', user: 'u2' });
    check('the owner\'s phone gets an alert from Ben', n2.length === 1 && n2[0].service === 'mobile_app_test_phone', JSON.stringify(n2));
    check('the owner sees it', (await own.home()).items.some(a => a.title === 'Ben\'s reply'));
    check('Ben doesn\'t (it\'s for the owner); nor does Sam', !(await ben.home()).items.some(a => a.title === 'Ben\'s reply') && !(await sam.home()).items.some(a => a.title === 'Ben\'s reply'));
    // Sam has no Home Assistant app: no alert, quietly
    await ben.ev(() => T.art('b3', 'b1', { title: 'For Sam' }));
    const n0 = (await calls({ domain: 'notify' })).length;
    check('sending to Sam, whose phone has no notify service, still goes out', await sendViaUi(ben, 'b3', 'u3'));
    check('…with no alert, and no error', (await calls({ domain: 'notify' })).length === n0 && (await sam.home()).items.some(a => a.title === 'For Sam') && await ben.ev(() => !HOME.outErr));
    // Settings: alerts off
    await own.ev(() => { $('#btn-settings').click(); });
    await own.page.waitForSelector('#s-share-alert');
    check('Settings has the alert switch, on by default', await own.ev(() => $('#s-share-alert').checked));
    await own.page.click('#s-share-alert'); await own.ev(() => $('#dlg-settings').close());
    await own.ev(() => T.art('a4', 'f1', { title: 'Quietly' }));
    await sendViaUi(own, 'a4', 'u2');
    check('with it off, a send makes no alert', (await shares()).some(s => s.ev.title === 'Quietly') && (await calls({ domain: 'notify', user: 'u1' })).length === 1);
  });

  await scenario('the text has a cap; the link is the way to the rest', async () => {
    await mock.reset({ users: people(), todo: [] });
    const [own, ben] = [await device('owner', 'u1'), await device('Ben', 'u2')];
    const long = Array.from({ length: 60 }, (_, i) => `<p>Paragraph ${i} ${'words '.repeat(30)}</p>`).join('');
    await own.ev(html => T.art('big', 'f1', { title: 'A long read', html }), long);
    await sendViaUi(own, 'big', 'u2');
    const s = (await shares()).find(x => x.ev.title === 'A long read');
    check('a long article goes as its start, within home-feed.js\'s 4,000 characters, cut at a paragraph', s && s.ev.body.length <= 4000 && /Paragraph \d+ (words )*words\n…$/.test(s.ev.body) && s.ev.link, `${s?.ev.body.length} chars`);
    const got = (await ben.home()).items.find(a => a.title === 'A long read');
    check('Ben\'s reader says it\'s a preview, and offers the full article', await ben.ev(async id => { selectArticle(id); await new Promise(r => setTimeout(r, 200)); return /Sent as a preview/.test($('#rbody').textContent) && !!$('#rbody [data-act="full"]'); }, got?.id));
  });

  await scenario('a send made away from home goes out later, on its own', async () => {
    await mock.reset({ users: people(), todo: [] });
    const [own, ben] = [await device('owner', 'u1'), await device('Ben', 'u2')];
    await own.ev(() => T.art('off', 'f1', { title: 'Sent offline' }));
    await own.ev(() => homePeople(true)); // the people were looked up at home, earlier
    await mock.config({ down: 'u1' });
    await own.ev(() => selectArticle('off'));
    await own.page.click('#rbody [data-act="send"]');
    await own.page.waitForSelector('#sd-list [data-uid="u2"]', { timeout: 5000 }); // from this phone's list
    await own.page.click('#sd-list [data-uid="u2"]');
    await waitFor(() => own.ev(() => !homeFlushing && !!HOME.outErr), 8000);
    const q = await own.ev(() => lsGet(HOME_OUT, []).length), toastTxt = await own.ev(() => $('#toast').textContent);
    check('offline, it waits in the outbox, and says so', q === 1 && !(await shares()).length && /gets it when/.test(toastTxt), `${q} queued; "${toastTxt}"`);
    await own.page.reload(); await own.page.waitForFunction(() => typeof S !== 'undefined' && S.ready);
    check('the outbox outlives a relaunch', await own.ev(() => lsGet(HOME_OUT, []).length) === 1);
    await mock.config({ down: '' });
    await own.ev(() => dispatchEvent(new Event('online'))); // back on the home network (the next minute's Home refresh does it too)
    const sent = await waitFor(async () => (await shares()).some(s => s.ev.title === 'Sent offline'), 8000);
    check('back home, it goes out with no one doing anything', sent && await own.ev(() => !lsGet(HOME_OUT, []).length), await own.ev(() => `outbox ${lsGet(HOME_OUT, []).length}, ${HOME.outErr || 'no error'}, home ${homeOn()}`));
    check('…with its alert', (await calls({ domain: 'notify', service: 'mobile_app_bens_iphone' })).length === 1);
    check('…and Ben gets it', (await ben.home()).items.some(a => a.title === 'Sent offline'));
    check('it went out once', (await shares()).filter(s => s.ev.title === 'Sent offline').length === 1);
  });

  // A share's notification, tapped (Shortcuts.swift: feedme://home/<key> → { action: 'home', key }, URL.pathComponents
  // decoding the key), on the phone of someone who doesn't follow the feed it's from.
  const CAL = 'https://www.youtube.com/feeds/videos.xml?channel_id=UCaaaaaaaaaaaaaaaaaaaaaa';
  const tapped = (d, url) => d.ev(k => appIntent({ action: 'home', key: k }), decodeURIComponent(new URL(url).pathname.slice(1)));
  const shown = (d, id) => waitFor(() => d.ev(id => S.selectedId === id && S.view.type === 'feed' && S.view.id === 'home' && document.body.classList.contains('reading'), id), 10000);
  const noErrToast = d => d.ev(() => !/follow that show|isn't here/.test($('#toast').textContent));
  const withShares = () => ({ ...people(), u1: profile([feed('f1', 'Owner feed'), { ...feed('cal', 'Calvin'), url: CAL }, { ...feed('pod', 'Some Podcast'), url: 'https://example.com/pod.xml' }]) });

  await scenario('a share\'s notification opens what was sent, for someone who doesn\'t follow its feed', async () => {
    await mock.reset({ users: withShares(), todo: [] });
    const [own, ben] = [await device('owner', 'u1'), await device('Ben', 'u2')];
    await own.ev(() => T.art('v1', 'cal', { title: 'Calvin\'s video', link: 'https://www.youtube.com/watch?v=dQw4w9WgXcQ', video: 'dQw4w9WgXcQ', html: '<p>What the video is about</p>' }));
    check('the owner sends Calvin\'s video to Ben', await sendViaUi(own, 'v1', 'u2'));
    const s = (await shares()).find(x => x.ev.title === 'Calvin\'s video'), n = (await calls({ domain: 'notify' }))[0];
    const url = 'feedme://home/' + encodeURIComponent(s?.ev.key);
    check('the notification links to the item itself (url and clickAction)', n?.data.data.url === url && n.data.data.clickAction === url, JSON.stringify(n?.data.data));
    check('the event carries the feed it\'s from and the video (home-feed.js data)', s?.ev.data?.feed?.url === CAL && s.ev.data.feed.title === 'Calvin' && s.ev.data.video === 'dQw4w9WgXcQ', JSON.stringify(s?.ev.data));
    check('Ben doesn\'t follow Calvin', await ben.ev(cal => !S.feeds.some(f => f.url === cal), CAL));
    await ben.ev(() => { setView({ type: 'all' }); }); // somewhere else in the app
    await tapped(ben, url);
    const id = await waitFor(() => ben.ev(() => [...S.articles.values()].find(a => a.feedId === 'home' && a.title === 'Calvin\'s video')?.id), 10000);
    check('tapping it opens the video in the reader, in Home', !!id && await shown(ben, id), await ben.ev(() => JSON.stringify({ sel: S.selectedId, view: S.view, toast: $('#toast').textContent })));
    check('…with no error', await noErrToast(ben), await ben.ev(() => $('#toast').textContent));
    const r = await ben.ev(() => ({ vid: readerHtml(S.articles.get(S.selectedId)).vid, player: !!$('#rbody .post > .player'), play: !!$('#rbody .vbar [data-act="ytplay"]'),
      pair: !!$('#rbody [data-act="pairfeed"]'), follow: $('#rbody [data-act="hfollow"]')?.textContent.trim() || '', send: !!$('#rbody [data-act="send"]') }));
    check('the YouTube player is set up: the video, its player and its controls', r.vid === 'dQw4w9WgXcQ' && r.player && r.play, JSON.stringify(r));
    check('…with no Pair podcast… for Home', !r.pair);
    check('the reader offers Follow Calvin, and Send to…', r.follow === 'Follow Calvin' && r.send, JSON.stringify(r));
    await ben.page.click('#rbody [data-act="ytplay"]').catch(() => {});
    check('Play doesn\'t throw (no feed to look up)', !ben.errors.length, ben.errors.join(' | '));
    // star it, mark it unread and read, send it on: none of it needs Calvin's feed
    await ben.ev(async () => { $('#btn-star').click(); toggleRead(); toggleRead(); });
    check('star and read work on it', await ben.ev(id => { const a = S.articles.get(id); return a.starred && a.read; }, id));
    check('Ben can send it on, and the feed and video go with it', await sendViaUi(ben, id, 'u1'));
    const on = (await shares()).find(x => x.ev.title === 'Calvin\'s video' && x.ev.by === 'Ben');
    check('…from Calvin, with Calvin\'s feed and the video', on?.ev.srcName === 'Calvin' && on.ev.data?.feed?.url === CAL && on.ev.data.video === 'dQw4w9WgXcQ', JSON.stringify(on?.ev));
    // Follow Calvin: the feed in Add, as a pasted address is (found and shown first)
    await ben.ev(id => selectArticle(id), id);
    await ben.page.click('#rbody [data-act="hfollow"]');
    const add = await waitFor(() => ben.ev(() => $('#dlg-add').open && $('#add-url').value), 3000);
    check('Follow Calvin opens Add with Calvin\'s feed', add === CAL, String(add));
    await ben.ev(() => $('#dlg-add').close());
    // the plain link opens Home
    await ben.ev(() => { closeReader(); setView({ type: 'all' }); appIntent({ action: 'feed', id: 'home' }); });
    check('feedme://feed/home (older builds\' notifications) opens Home, with no error', await ben.ev(() => S.view.type === 'feed' && S.view.id === 'home') && await noErrToast(ben));
    // an episode
    await own.ev(() => T.art('e1', 'pod', { title: 'An episode', link: 'https://example.com/ep1', audio: 'https://example.com/ep1.mp3', dur: 1800 }));
    await sendViaUi(own, 'e1', 'u2');
    const se = (await shares()).find(x => x.ev.title === 'An episode');
    check('a shared episode carries its audio', se?.ev.data?.audio === 'https://example.com/ep1.mp3' && se.ev.data.dur === 1800 && se.ev.data.feed?.title === 'Some Podcast', JSON.stringify(se?.ev.data));
    await tapped(ben, 'feedme://home/' + encodeURIComponent(se.ev.key));
    const eid = await waitFor(() => ben.ev(() => [...S.articles.values()].find(a => a.feedId === 'home' && a.title === 'An episode')?.id), 10000);
    check('tapping it opens the episode', !!eid && await shown(ben, eid));
    const ep = await ben.ev(() => ({ play: !!$('#rbody .episode [data-act="play"]'), pair: !!$('#rbody [data-act="pairfeed"]') }));
    check('…with its Play button, and no Pair YouTube… for Home', ep.play && !ep.pair, JSON.stringify(ep));
    await ben.ev(id => playEpisode(id, { autoplay: false }), eid);
    check('…and it loads in the player', await ben.ev(id => P.id === id && /ep1\.mp3$/.test(P.el.src || ''), eid));
    // an article
    await own.ev(() => T.art('t1', 'f1', { title: 'Plain article' }));
    await sendViaUi(own, 't1', 'u2');
    const st = (await shares()).find(x => x.ev.title === 'Plain article');
    await tapped(ben, 'feedme://home/' + encodeURIComponent(st.ev.key));
    const tid = await waitFor(() => ben.ev(() => [...S.articles.values()].find(a => a.feedId === 'home' && a.title === 'Plain article')?.id), 10000);
    check('tapping a shared article opens it, with its text', !!tid && await shown(ben, tid) && await ben.ev(() => /Body of t1/.test($('#rbody .content').textContent)));
    check('…and Follow Owner feed', await ben.ev(() => $('#rbody [data-act="hfollow"]')?.textContent.trim()) === 'Follow Owner feed');
  });

  await scenario('a notification for an item Home hasn\'t loaded yet: it opens when it arrives', async () => {
    await mock.reset({ users: withShares(), todo: [] });
    const [own, ben] = [await device('owner', 'u1'), await device('Ben', 'u2')];
    await ben.ev(() => { homeTick = (orig => () => { window.__ticks = (window.__ticks || 0) + 1; return orig(); })(homeTick); });
    // tapped before the item is on the list (as when Home loads after the app opens)
    const key = 'share:late1';
    await tapped(ben, 'feedme://home/' + encodeURIComponent(key));
    await sleep(1500);
    check('while it waits: Home is open, and no error', await ben.ev(() => S.view.type === 'feed' && S.view.id === 'home' && !!homeWant) && await noErrToast(ben), await ben.ev(() => $('#toast').textContent));
    // the event arrives, from a build without data: a YouTube link still plays
    await own.ev(k => new HF.Publisher({ send: haCall, source: { id: 'feed-me', name: 'Calvin' } }).post({ key: k, kind: 'activity', title: 'Late video', to: ['u2'], by: 'Test Person', link: 'https://youtu.be/dQw4w9WgXcQ', body: 'Sent a bit late' }), key);
    const id = await waitFor(() => ben.ev(() => [...S.articles.values()].find(a => a.feedId === 'home' && a.title === 'Late video')?.id), 10000);
    check('it opens once Home has it, on its own', !!id && await shown(ben, id), await ben.ev(() => JSON.stringify({ sel: S.selectedId, want: homeWant, ticks: window.__ticks })));
    check('…with no error, and the wait is over', await noErrToast(ben) && await ben.ev(() => !homeWant));
    check('a share from an older build (no data): its YouTube link plays', await ben.ev(() => readerHtml(S.articles.get(S.selectedId)).vid === 'dQw4w9WgXcQ' && !!$('#rbody .vbar [data-act="ytplay"]')));
    check('…and has no Follow (no feed to follow)', await ben.ev(() => !$('#rbody [data-act="hfollow"]')));
    // and one that never comes: Home stays open, with a note, not an error
    await ben.ev(() => { closeReader(); setView({ type: 'all' }); });
    await ben.ev(() => { openHomeItem('share:never'); homeWant.until = Date.now() + 1000; });
    const gaveUp = await waitFor(() => ben.ev(() => !homeWant), 8000);
    check('an item that never comes: the wait ends, Home is open, and it says so gently', gaveUp && await ben.ev(() => S.view.id === 'home' && /isn't in Home yet/.test($('#toast').textContent)), await ben.ev(() => $('#toast').textContent));
  });

  await browser.close();
} catch (e) {
  check('harness ran', false, e.stack);
} finally {
  mockProc.kill();
}

const secs = (Date.now() - t0) / 1000;
console.log('\n| result | check |\n|---|---|');
for (const r of rows) console.log(`| ${r.kind} | ${r.name} |`);
console.log(`\n${rows.filter(r => r.kind === 'pass').length} passed, ${failed} failed, in ${secs.toFixed(1)} s`);
process.exit(failed ? 1 : 0);

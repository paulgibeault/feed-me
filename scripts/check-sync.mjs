#!/usr/bin/env node
// The Home Assistant sync contract (audit docs/ha-sync-review.md, S1; issue #57): index.html in two or three WebKit
// pages ("devices", each its own storage), each with a stubbed window.native (caps 'auth', a fixed access token for
// one of the mock's users), against ios/scripts/mock_ha.py: the owner u1 (admin), Ben u2 (admin) and Sam u3 (not an
// admin), each with their own user data, plus size limits and drop / hang / fail switches.
//
//   npm run check:sync   (or NODE_PATH=<a node_modules with playwright> node scripts/check-sync.mjs)
//   HA_PORT=8243 (the mock's port)   STRICT=1 (an expectFail that passes fails the run)
//
// Each finding from the audit that isn't fixed yet is an expectFail('G<n>', ...) for the intended behaviour: it
// doesn't fail the run while it fails, and shouts XPASS once it passes, so whoever fixed it turns it into a check.
// Exits non-zero if a check fails.
import { createRequire } from 'node:module';
import { readFileSync, existsSync } from 'node:fs';
import { spawn, execFileSync } from 'node:child_process';
import { fileURLToPath } from 'node:url';
import { dirname, join, resolve, extname } from 'node:path';
import { gunzipSync } from 'node:zlib';

const require = createRequire(import.meta.url);
const { webkit } = require('playwright');
const here = dirname(fileURLToPath(import.meta.url)), root = resolve(here, '..');
const t0 = Date.now();
const PORT = +process.env.HA_PORT || 8243;
const HA = `http://127.0.0.1:${PORT}`;
const APP = 'http://feedme.test'; // the page, served by the route below (no second server, no second port)
// Older builds, for the format scenarios, from git: index.html before the sync format grew (#66), and main before
// stars moved into bucket keys (#58, v2).
const OLD_BUILD = 'ab8c8c2', V1_BUILD = 'cf9cf1b';
const gitHtml = sha => { try { return execFileSync('git', ['-C', root, 'show', `${sha}:index.html`], { maxBuffer: 64 << 20 }); } catch { return null; } };
const oldHtml = gitHtml(OLD_BUILD), v1Html = gitHtml(V1_BUILD);
const mockProc = spawn('python3', [join(root, 'ios/scripts/mock_ha.py'), String(PORT)], { stdio: ['ignore', 'ignore', 'inherit'] });

const rows = []; let failed = 0, xpassed = 0;
const tag = () => `[${((Date.now() - t0) / 1000).toFixed(1)}s]`;
const check = (name, ok, extra = '') => {
  rows.push({ name, kind: ok ? 'pass' : 'FAIL' }); if (!ok) failed++;
  console.log(`${ok ? 'ok   ' : 'FAIL '} ${name}${extra ? ' — ' + extra : ''}`);
};
const expectFail = (g, name, ok, extra = '') => {
  rows.push({ name, kind: ok ? `XPASS ${g}` : `xfail ${g}` });
  if (ok) { xpassed++; console.log(`\n!!!!! XPASS ${g}: ${name} now passes. Fixed? Make it a check(). ${extra}\n`); }
  else console.log(`xfail ${g.padEnd(4)} ${name}${extra ? ' — ' + extra : ''}`);
};

// --- the mock ---
const mock = {
  async reset(body = {}) { await fetch(HA + '/mock/reset', { method: 'POST', body: JSON.stringify(body) }); },
  async config(q) { return (await fetch(HA + '/mock/config?' + new URLSearchParams(q))).json(); },
  async state() { return (await fetch(HA + '/mock/state')).json(); },
  async doc(user) { return (await this.state()).users[user]; },
  // a user's user data keys and their sizes; a star bucket's records (gunzipped); all their star records
  async keys(user = 'u1') { return (await fetch(`${HA}/mock/keys?user=${user}`)).json(); },
  async value(user, key) { return (await (await fetch(`${HA}/mock/keys?user=${user}&key=${encodeURIComponent(key)}`)).json()).value; },
  async bucket(user, key) { const v = await this.value(user, key); return v ? JSON.parse(gunzipSync(Buffer.from(v.z, 'base64'))) : {}; },
  async stars(user = 'u1') {
    const out = {};
    for (const k of Object.keys(await this.keys(user)).filter(k => k.startsWith('feed_me.s.'))) Object.assign(out, await this.bucket(user, k));
    return out;
  },
  // the set_user_data commands in the log from line `from` on, by key
  async writes(from = 0) { return (await this.state()).log.slice(from).filter(l => l.startsWith('ws frontend/set_user_data')).map(l => l.split(' ')[2]); },
  async logLen() { return (await this.state()).log.length; },
};
const feed = (id, title, extra = {}) => ({ id, url: `https://example.com/${id}.xml`, title, folder: '', siteUrl: '', at: 1000, fat: 1000, pat: 0, prat: 0, ...extra });
const profile = (feeds, extra = {}) => ({ v: 1, at: 1000, feeds, gone: {}, stars: {}, ...extra });
const starter = { starter: [{ url: 'https://example.com/s1.xml', title: 'Starter one', folder: 'Home', siteUrl: '' },
  { url: 'https://example.com/s2.xml', title: 'Starter two', folder: 'Home', siteUrl: '' }], by: 'Test Person', at: 1000 };
const waitFor = async (fn, ms, step = 100) => { const end = Date.now() + ms; for (;;) { const v = await fn(); if (v || Date.now() > end) return v; await new Promise(r => setTimeout(r, step)); } };

// --- the stubbed app: what WebViewController injects, reduced to the auth bridge ---
// window.native.ha and the signed-in user come from localStorage '__stub' over the device's defaults, so a test can
// "connect" or "switch person" and reload, as the app does. As a Debug build (native.debug), whose Auth.swift
// normalize refuses plain http but to loopback (G12, #59): ha.set does the same, and records the address it accepts.
// __stub.refresh plays Auth.swift's token refresh being refused (G9): '403' (no invalid_grant: an error, still signed
// in), 'invalid_grant' (the app ends the session), 'auth' (an auth error the app keeps the session through).
function stub(def) {
  const cfg = () => ({ ...def, ...JSON.parse(localStorage.getItem('__stub') || '{}') });
  const set = p => localStorage.setItem('__stub', JSON.stringify({ ...JSON.parse(localStorage.getItem('__stub') || '{}'), ...p }));
  const on = {};
  window.__calls = [];
  window.native = {
    caps: ['auth'], debug: true,
    get ha() { return cfg().ha; },
    async call(m, a = {}) {
      window.__calls.push({ m, a }); const c = cfg();
      if (m === 'auth.state') return { signedIn: !!(c.ha && c.user), ha: c.ha };
      if (m === 'auth.token' || m === 'auth.signIn') {
        if (!c.ha || !c.user) throw new Error('AUTH: Not signed in');
        if (c.refresh === '403') throw new Error('Home Assistant refused to renew the sign-in (403); trying again later');
        if (c.refresh === 'invalid_grant') { set({ user: '', refresh: '' }); throw new Error('AUTH: Your Home Assistant sign-in expired'); }
        if (c.refresh === 'auth') throw new Error('AUTH: Your Home Assistant sign-in expired');
        return { access_token: 'tok-' + c.user, expires: Date.now() + 3600e3 };
      }
      if (m === 'auth.signOut') return {};
      if (m === 'ha.set') {
        let u; try { u = new URL(/:\/\//.test(a.url) ? a.url : 'https://' + a.url); } catch { throw new Error("That isn't a web address"); }
        if (u.protocol === 'http:' && !(window.native.debug && /^(127(\.\d{1,3}){3}|localhost|\[::1\])$/.test(u.hostname)))
          throw new Error('Home Assistant needs an https:// address: plain http would send your sign-in across the network unencrypted.');
        window.__haSet = a.url; return {};
      }
      throw new Error('Unknown method ' + m);
    },
    on(e, f) { (on[e] ||= []).push(f); },
    _emit(e, x) { (on[e] || []).forEach(f => f(x)); },
  };
  // test helpers: the page's own functions, as the UI calls them
  window.T = {
    add(url, title, folder = '') { const id = hash(url); S.feeds.push({ id, url, title, folder, siteUrl: '', error: '' }); saveFeeds(); return id; },
    edit(id, patch) { Object.assign(S.feedMap.get(id), patch); saveFeeds(); },
    remove(id) { removeFeed(id); },
    feeds() { return S.feeds.map(f => ({ id: f.id, title: f.title, folder: f.folder || '' })).sort((a, b) => a.id < b.id ? -1 : 1); },
    art(id, feedId, extra = {}) {
      const a = { id, feedId, title: 'Article ' + id, link: 'https://example.com/a/' + id, author: '', date: Date.now() - 6e4, raw: '',
        html: '<p>Body of ' + id + '</p>', text: 'Body of ' + id, read: false, starred: false, added: Date.now(), lastSeen: Date.now(), ...extra };
      S.articles.set(id, a); invalidateDups(); markDirty(a); return id;
    },
    star(id, on) { const a = S.articles.get(id); a.starred = on; markDirty(a); starChanged(a); },
    // a sync now, after any already under way; the retry it may schedule after a failure is left to run (#59)
    async sync() {
      clearTimeout(syncTimer); syncTimer = null; if (typeof syncRetry !== "undefined") syncRetry.ok(); // not in the older builds
      while (AC.busy) await AC.busy;
      do { await sync(); } while (AC.busy);
      clearTimeout(syncTimer); syncTimer = null; AC.again = false;
      return { err: AC.err, last: AC.last };
    },
    account() { renderAccount(); return $('#s-account').innerText.replace(/\s+/g, ' ').trim(); },
  };
}

let browser;
const devices = [];
async function device(name, def) {
  const ctx = await browser.newContext({ viewport: { width: 390, height: 844 }, isMobile: true, hasTouch: true });
  await ctx.route('**/*', route => {
    const u = new URL(route.request().url());
    if (u.origin === APP) {
      if (u.pathname === '/index-old.html' && oldHtml) return route.fulfill({ status: 200, contentType: 'text/html', body: oldHtml });
      if (u.pathname === '/index-v1.html' && v1Html) return route.fulfill({ status: 200, contentType: 'text/html', body: v1Html });
      const f = join(root, decodeURIComponent(u.pathname));
      if (!f.startsWith(root) || !existsSync(f) || u.pathname === '/') return route.fulfill({ status: 404, body: '' });
      const type = { '.html': 'text/html', '.js': 'text/javascript', '.css': 'text/css', '.json': 'application/json', '.svg': 'image/svg+xml', '.png': 'image/png' }[extname(f)] || 'application/octet-stream';
      return route.fulfill({ status: 200, contentType: type, body: readFileSync(f) });
    }
    if (u.origin === HA) return route.continue();
    return route.abort(); // feeds, proxies, images: nothing leaves this machine
  });
  await ctx.addInitScript(stub, { ha: HA, user: 'u1', ...def });
  const page = await ctx.newPage();
  const errors = [], logs = []; page.on('pageerror', e => errors.push(e.message)); page.on('console', m => logs.push(m.text()));
  const d = {
    name, ctx, page, errors, logs,
    ev: (fn, arg) => page.evaluate(fn, arg),
    async open() { await page.goto(APP + (def.old ? '/index-old.html' : def.v1 ? '/index-v1.html' : '/index.html')); await this.idle(def.idle); return this; },
    async reload() { await page.reload(); await this.idle(); return this; },
    idle: (ms = 8000) => page.waitForFunction(() => typeof S !== 'undefined' && S.ready && !AC.busy && (!AC.auth || AC.last || AC.err || AC.welcome), null, { timeout: ms }),
    sync: () => page.evaluate(() => T.sync()),
    feeds: () => page.evaluate(() => T.feeds()),
    stub: async patch => page.evaluate(p => localStorage.setItem('__stub', JSON.stringify({ ...JSON.parse(localStorage.getItem('__stub') || '{}'), ...p })), patch),
    close: () => ctx.close(),
  };
  devices.push(d);
  return d.open();
}
const ids = fs => fs.map(f => f.id).sort().join(',');
const titleOf = (fs, id) => fs.find(f => f.id === id)?.title;

async function scenario(name, fn) {
  const s = Date.now();
  console.log(`\n# ${name}`);
  try { await fn(); } catch (e) { check(`${name}: ran to the end`, false, e.message.split('\n')[0]); }
  for (const d of devices.splice(0)) { if (d.errors.length) check(`${name}: no page errors on ${d.name}`, false, d.errors.join(' | ')); await d.close().catch(() => {}); }
  console.log(`  (${((Date.now() - s) / 1000).toFixed(1)}s)`);
}

try {
  for (let i = 0; i < 50; i++) { try { await mock.state(); break; } catch { await new Promise(r => setTimeout(r, 100)); } }
  browser = await webkit.launch();

  await scenario('two devices converge: add, rename, re-folder, remove', async () => {
    await mock.reset({ users: { u1: profile([feed('f1', 'One'), feed('f2', 'Two'), feed('f4', 'Four')]) } });
    const [A, B] = [await device('A', {}), await device('B', {})];
    check('both devices load the profile', ids(await A.feeds()) === 'f1,f2,f4' && ids(await B.feeds()) === 'f1,f2,f4');
    const f3 = await A.ev(() => { const id = T.add('https://example.com/f3.xml', 'Three'); T.edit('f1', { title: 'One renamed' }); T.edit('f2', { folder: 'News' }); T.remove('f4'); return id; });
    await A.sync(); await B.sync();
    const fb = await B.feeds(), doc = await mock.doc('u1');
    check('B gets the added feed', fb.some(f => f.id === f3));
    check('B gets the rename', titleOf(fb, 'f1') === 'One renamed');
    check('B gets the new folder', fb.find(f => f.id === 'f2')?.folder === 'News');
    check('B drops the removed feed; HA keeps a tombstone', !fb.some(f => f.id === 'f4') && !!doc.gone.f4);
    check('A and B end up identical', JSON.stringify(fb) === JSON.stringify(await A.feeds()));
    const writes = async () => (await mock.state()).log.filter(l => /^ws frontend\/set_user_data/.test(l)).length, w0 = await writes();
    await A.sync(); await B.sync(); await A.sync();
    check('once converged, a sync with nothing new doesn\'t write', w0 > 0 && await writes() === w0, `${(await writes()) - w0} writes`);
  });

  await scenario('concurrent conflicting edits', async () => {
    await mock.reset({ users: { u1: profile([feed('f1', 'One'), feed('f2', 'Two')]) } });
    const [A, B] = [await device('A', {}), await device('B', {})];
    await A.ev(() => T.edit('f1', { title: 'A name' })); await new Promise(r => setTimeout(r, 20));
    await B.ev(() => T.edit('f1', { title: 'B name' }));
    await A.sync(); await B.sync(); await A.sync();
    const doc = await mock.doc('u1');
    check('same field: the newest change wins everywhere', titleOf(await A.feeds(), 'f1') === 'B name' && titleOf(await B.feeds(), 'f1') === 'B name' && titleOf(doc.feeds, 'f1') === 'B name');
    await A.ev(() => T.edit('f2', { title: 'Two renamed on A' })); await new Promise(r => setTimeout(r, 20));
    await B.ev(() => T.edit('f2', { folder: 'Moved on B' }));
    await A.sync(); await B.sync(); await A.sync();
    const f2 = (await A.feeds()).find(f => f.id === 'f2');
    check('different fields: the folder from B survives', f2.folder === 'Moved on B');
    check('G10: different fields: the rename from A survives B\'s later re-folder', f2.title === 'Two renamed on A', `title is "${f2.title}"`);
    const d2 = (await mock.doc('u1')).feeds.find(f => f.id === 'f2');
    check('G10: HA has both, each with its own time', d2.title === 'Two renamed on A' && d2.folder === 'Moved on B' && d2.ft?.title < d2.fat, JSON.stringify(d2));
  });

  await scenario('tombstones', async () => {
    await mock.reset({ users: { u1: profile([feed('f1', 'One'), feed('f2', 'Two')]) } });
    const [A, B] = [await device('A', {}), await device('B', {})];
    await A.ev(() => T.remove('f2')); await A.sync();
    await B.sync(); // B still had f2, with its older time
    const doc = await mock.doc('u1');
    check('a removal on A removes it on B', !(await B.feeds()).some(f => f.id === 'f2'));
    check('B\'s stale copy does not bring it back to HA', !doc.feeds.some(f => f.id === 'f2') && !!doc.gone.f2);
    await B.ev(() => T.add('https://example.com/f2.xml', 'Two again')); // hash(url) id, not 'f2': a deliberate re-add of the same address
    await new Promise(r => setTimeout(r, 20));
    await B.ev(() => { const f = S.feeds.find(f => f.url === 'https://example.com/f2.xml'); f.id = 'f2'; saveFeeds(); }); // same id as the removed one
    await B.sync(); await A.sync();
    check('re-adding after the removal wins over the tombstone', (await A.feeds()).some(f => f.id === 'f2'));
  });

  await scenario('stars with snapshots', async () => {
    await mock.reset({ users: { u1: profile([feed('f1', 'One')]) } });
    const [A, B] = [await device('A', {}), await device('B', {})];
    const long = '<p>' + 'A long article, past the old 8,000-character cap. '.repeat(400) + '</p>'; // 20,400 characters
    await A.ev(long => {
      T.art('s1', 'f1', { html: '<p>Full <b>text</b> of the starred one</p>' }); T.star('s1', true);
      T.art('s2', 'f1', { html: '<p>Feed teaser</p>', full: long }); T.star('s2', true);
    }, long);
    await A.sync(); await B.sync();
    const b = await B.ev(() => { const a = S.articles.get('s1'), c = S.articles.get('s2'); return a && { starred: a.starred, title: a.title, html: a.html, full: c?.full, shown: c && fullShown(c) }; });
    check('a star on A shows on B, which never fetched the article', b?.starred === true && b.title === 'Article s1');
    check('the snapshot carries the article\'s text', /Full <b>text<\/b>/.test(b?.html || ''));
    check('a full text over 8,000 characters reaches B whole, and shows', b?.full?.length === long.length && b.shown === true, `${b?.full?.length} of ${long.length} characters`);
    const d0 = await mock.doc('u1'), st0 = await mock.stars('u1');
    check('HA: the stars are in a bucket key (gzipped), the profile is v2 with an index, inline stars empty',
      d0.v === 2 && !Object.keys(d0.stars).length && st0.s1?.on === 1 && st0.s2?.a?.full === long && Object.values(d0.chunks).reduce((t, c) => t + c.n, 0) === 2, JSON.stringify(d0.chunks));
    check('this device keeps only { on, at } per star in localStorage', await A.ev(() => Object.values(lsGet('feedme.stars', {})).every(s => Object.keys(s).join() === 'on,at')));
    await B.ev(() => T.star('s1', false)); await B.sync(); await A.sync();
    const st = await mock.stars('u1');
    check('an unstar on B reaches A, and HA keeps it as a dated tombstone', (await A.ev(() => S.articles.get('s1').starred)) === false && st.s1?.on === 0 && !st.s1.a);
    const acct = await A.ev(() => T.account());
    check('Settings: "Stars: 1 · N KB in Home Assistant", no warning', /Stars: 1 · \d+ KB in Home Assistant/.test(acct) && !/Over 10 MB/.test(acct), acct);
  });

  await scenario('lost update: two devices of one person sync at the same moment', async () => {
    await mock.reset({ users: { u1: profile([feed('f1', 'One')]) } });
    const [A, B] = [await device('A', {}), await device('B', {})];
    await mock.config({ delay: 'frontend/get_user_data:800,frontend/set_user_data:500' }); // both read before either writes
    await A.ev(() => T.add('https://example.com/fa.xml', 'From A')); await B.ev(() => T.add('https://example.com/fb.xml', 'From B'));
    await Promise.all([A.sync(), B.sync()]);
    await mock.config({ delay: '' });
    const after = (await mock.doc('u1')).feeds.map(f => f.title);
    expectFail('G8', 'both changes are in HA after one sync each', after.includes('From A') && after.includes('From B'), `HA has ${after.join(', ')}`);
    await A.sync(); await B.sync();
    const later = (await mock.doc('u1')).feeds.map(f => f.title);
    check('converges once each device syncs again', later.includes('From A') && later.includes('From B'));
  });

  await scenario('a dropped connection mid-write', async () => {
    await mock.reset({ users: { u1: profile([feed('f1', 'One')]) } });
    const A = await device('A', {});
    await mock.config({ drop_on: 'frontend/set_user_data' });
    await A.ev(() => { T.add('https://example.com/fd.xml', 'Dropped'); T.art('d1', 'f1'); T.star('d1', true); }); // a star too: its bucket is the first write
    const r = await A.sync();
    check('the failure is reported', /connection|reach/i.test(r.err), `"${r.err}"`);
    check('Settings shows it', /Couldn't sync/.test(await A.ev(() => T.account())));
    await mock.config({ drop_on: '' });
    const r2 = await A.sync();
    check('the next sync delivers the change', !r2.err && (await mock.doc('u1')).feeds.some(f => f.title === 'Dropped'), `"${r2.err}"`);
    const d = await mock.doc('u1');
    check('and the star, with the index pointing at its bucket', (await mock.stars('u1')).d1?.on === 1 && Object.values(d.chunks).reduce((t, c) => t + c.n, 0) === 1);
  });

  await scenario('people stay separate; switching person on one device', async () => {
    await mock.reset({ users: { u1: profile([feed('f1', 'Owner feed')]), u2: profile([feed('b1', 'Ben feed')]) } });
    const [A, Bn] = [await device('owner', {}), await device('ben', { user: 'u2' })];
    await A.ev(() => T.add('https://example.com/o2.xml', 'Owner second')); await A.sync();
    check('Ben\'s device and profile don\'t get the owner\'s feeds', ids(await Bn.feeds()) === 'b1' && ids((await mock.doc('u2')).feeds) === 'b1');
    // Settings → Sign out (confirmed), then Ben signs in with the sign-in sheet. closeWs: the sheet took longer than
    // the socket's 20 s idle, so the next sync opens a new one.
    // agree: the answer to "Switch to Ben?" (#60)
    const switchTo = (d, user, closeWs, agree = true) => d.ev(async () => { window.askConfirm = async () => true; await accountAction('signout'); }).then(() => d.stub({ user }))
      .then(() => d.ev(async ([closeWs, agree]) => {
        window.__asked = 0; window.__askedWhat = ''; window.askConfirm = async o => { window.__asked++; window.__askedWhat = o.body; return agree; };
        if (closeWs) { try { (await wsP)?.close(); } catch {} for (let i = 0; wsP && i < 100; i++) await new Promise(r => setTimeout(r, 20)); }
        await haNativeSignIn(); await T.sync();
        return { user: AC.user?.name, err: AC.err, auth: !!AC.auth };
      }, [closeWs, agree]));
    // the owner's phone: something read, and a change still waiting for its 2 s sync, then Ben signs in on it
    await A.ev(() => { T.art('r1', 'f1', { read: true }); T.add('https://example.com/pending.xml', 'Pending'); clearTimeout(syncTimer); syncTimer = null; });
    const sw = await switchTo(A, 'u2', true);
    const fa = await A.feeds();
    check('after the switch the device shows Ben\'s feeds only', sw.user === 'Ben' && ids(fa) === 'b1', `${sw.user}: ${ids(fa)} ${sw.err}`);
    const owner = (await mock.doc('u1')).feeds.map(f => f.title);
    check('G2: the owner\'s pending change is pushed before the device switches', owner.includes('Pending'), `owner's HA: ${owner.join(', ')}`);
    check('G2: the person is asked before local state is discarded', (await A.ev(() => window.__asked)) > 0);
    check('G2: Ben\'s profile didn\'t get the owner\'s feeds', ids((await mock.doc('u2')).feeds) === 'b1', ids((await mock.doc('u2')).feeds));
    // and back to the owner: everything of theirs comes back from HA, nothing lost (#60's done-when)
    const back = await switchTo(A, 'u1', true), fb = (await A.feeds()).map(f => f.title).sort().join(', ');
    check('G2: owner → Ben → owner on one device loses nothing', back.user === 'Test Person' && fb === 'Owner feed, Owner second, Pending'
      && ids((await mock.doc('u2')).feeds) === 'b1', `${back.user}: ${fb} ${back.err}`);
    // a change that couldn't be sent at sign-out (HA unreachable) is named in the question, and saying no keeps it
    const E = await device('E', {});
    await E.ev(() => T.add('https://example.com/e1.xml', 'Owner E')); await E.sync();
    await mock.config({ drop_on: 'frontend/get_user_data' });
    await E.ev(() => { T.add('https://example.com/e2.xml', 'Unsent'); clearTimeout(syncTimer); syncTimer = null; });
    await E.ev(async () => { window.askConfirm = async () => true; await accountAction('signout'); });
    await mock.config({ drop_on: '' });
    const no = await switchTo(E, 'u2', true, false), fe = (await E.feeds()).map(f => f.title).sort().join(', ');
    const what = await E.ev(() => window.__askedWhat);
    check('G2: the question names the change that never reached HA', /1 change by Test Person/.test(what), `"${what}"`);
    check('G2: saying no keeps the owner\'s feeds and its outbox, and signs Ben out', !no.auth && /Owner E.*Unsent/.test(fe) && !/Ben/.test(fe)
      && (await E.ev(() => syncPending())) === 1 && ids((await mock.doc('u2')).feeds) === 'b1', `auth=${no.auth}: ${fe}`);
    // the same, but Ben signs in within 20 s of the sign-out, while the owner's socket is still open
    const C = await device('C', {});
    const sc = await switchTo(C, 'u2', false);
    check('signing in as Ben right after the owner signs out syncs as Ben, not over the owner\'s open socket', sc.user === 'Ben', `synced as ${sc.user}`);
    // and with Ben's profile failing to load
    const D = await device('D', {});
    await D.ev(() => T.add('https://example.com/d.xml', 'Owner local')); await D.sync();
    await mock.config({ fail: 'frontend/get_user_data' });
    await switchTo(D, 'u2', true);
    await mock.config({ fail: '' });
    const fd = await D.feeds();
    check('G2: a failed fetch of the new profile leaves the device\'s data alone', fd.length > 0, `${fd.length} feeds left`);
  });

  await scenario('a feed starred while no Home Assistant is connected', async () => {
    const old = Date.now() - 3600e3;
    await mock.reset({ users: { u1: profile([feed('f1', 'One')], { stars: { x1: { on: 1, at: old, a: { feedId: 'f1', title: 'Article x1', link: 'https://example.com/a/x1', date: old, text: 'x' } } } }) } });
    const D = await device('D', { ha: '', user: '' });
    await D.ev(() => { T.add('https://example.com/f1.xml', 'One'); const f = S.feeds[0]; f.id = 'f1'; saveFeeds(); T.art('x1', 'f1', { starred: true }); });
    await D.ev(() => { T.star('x1', false); flush(); }); // unstarred an hour after the star in HA, with no HA
    await D.stub({ ha: HA, user: 'u1' }); // connect and sign in: the app reloads the page
    await D.reload();
    const st = await D.ev(() => S.articles.get('x1')?.starred), hs = (await mock.stars('u1')).x1;
    check('G11: the later unstar wins over HA\'s older star', st === false && hs?.on === 0, `starred=${st}, HA on=${hs?.on}`);
  });

  await scenario('a profile from a newer build', async () => {
    await mock.reset({ users: { u1: profile([feed('f1', 'One', { fut: 'keep me' }), feed('f2', 'Two')], { x_future: { readSince: 123 } }) } });
    const A = await device('A', {});
    const r1 = await A.ev(() => { T.edit('f1', { title: 'One renamed' }); return T.sync(); }); // this device's f1 is now the newer
    const d1 = await mock.doc('u1');
    check('the write went through', !r1.err && titleOf(d1.feeds, 'f1') === 'One renamed', r1.err);
    check('G3: an unknown top-level key survives an older build\'s write', d1.x_future?.readSince === 123);
    check('G3: an unknown field of a feed this build changed survives its write', d1.feeds.find(f => f.id === 'f1')?.fut === 'keep me');
    check('a v1 profile becomes v2 (its stars moved to bucket keys), with an index', d1.v === 2 && typeof d1.chunks === 'object');
    check('Settings says nothing about updating for a v1 or v2 profile', !/Update Feed Me/.test(await A.ev(() => T.account())));
    await mock.reset({ users: { u1: profile([feed('f1', 'One')], { v: 3, x_future: { readSince: 123 } }) } });
    await A.reload();
    const r2 = await A.ev(() => { T.edit('f1', { title: 'One renamed again' }); return T.sync(); });
    const d2 = await mock.doc('u1');
    check('the v3 profile was read', !r2.err, r2.err);
    check('G3: a v3 profile is not overwritten wholesale by a v2 build', d2.v === 3 && d2.x_future?.readSince === 123, `v=${d2.v}`);
    check('the known fields still merge into it', titleOf(d2.feeds, 'f1') === 'One renamed again');
    check('Settings says "Update Feed Me to sync"', /Update Feed Me to sync/.test(await A.ev(() => T.account())));
    check('a debug line gives the profile\'s size', A.logs.some(l => /^Feed Me sync: profile [\d.]+ KB, stars [\d.]+ MB in \d+ keys \(\d+ written\), 2 feeds, 0 stars, v3 \(from a newer Feed Me/.test(l)), A.logs.filter(l => /Feed Me sync/.test(l)).pop());
    // remote fields of the wrong type: nothing breaks, and each lands as its type
    await mock.reset({ users: { u1: { v: 1, at: 1000, gone: { f9: 'soon', f8: 5000 }, stars: { s1: { on: 1, at: 'x', a: { title: 7, feedId: 'f1', link: {}, date: 'garbage', dur: 'long' } }, s2: 'nope' },
      feeds: [feed('f1', 42, { folder: ['x'], siteUrl: null, at: 'yesterday', pair: 7, priority: 'yes', ft: { title: 'x' } }), { id: 5, url: 'https://example.com/n.xml' }, 'junk', null] } } });
    const W = await device('W', {}); // a fresh device, so nothing local outranks the profile
    const t = await W.ev(() => { const f = S.feedMap.get('f1'), a = S.articles.get('s1'); return { n: S.feeds.length, title: f?.title, folder: f?.folder, siteUrl: f?.siteUrl, pair: f?.pair, prio: f?.priority, at: f?.at, ftt: f?.ft?.title, gone: lsGet('feedme.gone', {}), star: a && { title: a.title, link: a.link, date: a.date, dur: a.dur } }; });
    check('remote fields of the wrong type are checked', t.n === 1 && t.title === '' && t.folder === '' && t.siteUrl === '' && !t.pair && !t.prio && t.at === 0 && t.ftt === 0 && !('f9' in t.gone) && t.star?.title === '(untitled)' && t.star.link === '' && t.star.date > 0 && t.star.dur === 0, JSON.stringify(t));
  });

  await scenario('an older build (before #58) and this one share a profile', async () => {
    if (!oldHtml) { check(`git show ${OLD_BUILD}:index.html (the older build)`, false); return; }
    await mock.reset({ users: { u1: profile([feed('f1', 'One'), feed('f2', 'Two')]) } }); // as v1 builds write it: no ft
    const N = await device('new', {});
    await N.ev(() => { T.art('n1', 'f1', { full: '<p>' + 'Kept in a bucket. '.repeat(600) + '</p>' }); T.star('n1', true); });
    await N.sync();
    const d0 = await mock.doc('u1');
    check('this build migrates a v1 profile: each feed gets ft, dated from its at (and v becomes 2)', d0.v === 2 && d0.feeds.every(f => f.ft?.title === 1000 && f.ft?.url === 1000) && ids(d0.feeds) === 'f1,f2', JSON.stringify(d0.feeds[0]));
    const O = await device('old', { old: true });
    check('the older build reads the migrated profile', ids(await O.feeds()) === 'f1,f2' && !O.errors.length, O.errors.join(' | '));
    await O.ev(() => T.edit('f1', { title: 'One renamed on old' })); await O.sync();
    const d1 = await mock.doc('u1');
    check('the older build\'s write: its rename is in HA', titleOf(d1.feeds, 'f1') === 'One renamed on old');
    check('the older build\'s write keeps ft on the feeds it didn\'t change', d1.feeds.find(f => f.id === 'f2')?.ft?.title === 1000);
    await new Promise(r => setTimeout(r, 20));
    await N.ev(() => T.edit('f1', { folder: 'Later on new' })); await N.sync();
    const d2 = await mock.doc('u1'), f1 = d2.feeds.find(f => f.id === 'f1');
    check('this build then re-folders it: the older build\'s rename survives (its at dates the title)', f1.title === 'One renamed on old' && f1.folder === 'Later on new', JSON.stringify(f1));
    await O.sync();
    const fo = (await O.feeds()).find(f => f.id === 'f1');
    check('and the older build picks both up', fo.title === 'One renamed on old' && fo.folder === 'Later on new');
    // the older build rewrote the profile as v1, without the index: this build reads every bucket and puts it back
    check('the older build\'s write drops the index and v2 (as expected of it)', d1.v === 1 && !d1.chunks);
    const st = await mock.stars('u1');
    check('this build puts v2 and the index back; the star in its bucket survived', d2.v === 2 && d2.chunks && Object.values(d2.chunks).reduce((t, c) => t + c.n, 0) === 1 && st.n1?.on === 1 && st.n1.a.full.length > 10000, JSON.stringify(d2.chunks));
  });

  await scenario('main before this PR (v1 stars inline) and this one share a profile', async () => {
    if (!v1Html) { check(`git show ${V1_BUILD}:index.html (the v1 build)`, false); return; }
    const t0 = Date.now() - 3600e3;
    await mock.reset({ users: { u1: profile([feed('f1', 'One')], { stars: { old1: { on: 1, at: t0, a: { feedId: 'f1', title: 'Starred inline', link: 'https://example.com/a/old1', date: t0, html: '<p>Inline</p>' } } } }) } });
    const N = await device('new', {});
    const d0 = await mock.doc('u1'), st0 = await mock.stars('u1');
    check('this build moves a v1 profile\'s inline stars into a bucket and empties the inbox', d0.v === 2 && !Object.keys(d0.stars).length && st0.old1?.on === 1 && (await N.ev(() => S.articles.get('old1')?.starred)) === true);
    const O = await device('v1', { v1: true });
    check('the v1 build reads the v2 profile; Settings says "Update Feed Me"', ids(await O.feeds()) === 'f1' && /Update Feed Me/.test(await O.ev(() => T.account())) && !O.errors.length, O.errors.join(' | '));
    await O.ev(() => { T.art('o1', 'f1', { html: '<p>Starred on the v1 build</p>' }); T.star('o1', true); T.edit('f1', { title: 'One renamed on v1' }); });
    await O.sync();
    const d1 = await mock.doc('u1');
    check('the v1 build\'s write keeps v2 and the index; its star is in the inbox', d1.v === 2 && JSON.stringify(d1.chunks) === JSON.stringify(d0.chunks) && d1.stars.o1?.on === 1);
    await N.sync();
    const d2 = await mock.doc('u1'), st2 = await mock.stars('u1');
    const n2 = await N.ev(() => ({ o1: S.articles.get('o1')?.starred, html: S.articles.get('o1')?.html, title: S.feedMap.get('f1')?.title }));
    check('this build folds the v1 build\'s star into a bucket, empties the inbox, and shows it', n2.o1 === true && /Starred on the v1 build/.test(n2.html) && st2.o1?.on === 1 && !Object.keys(d2.stars).length, JSON.stringify(n2));
    check('and gets the v1 build\'s rename', n2.title === 'One renamed on v1');
    await new Promise(r => setTimeout(r, 20));
    await O.ev(() => T.star('o1', false)); await O.sync(); await N.sync();
    check('an unstar on the v1 build reaches this one and the bucket', (await N.ev(() => S.articles.get('o1')?.starred)) === false && (await mock.stars('u1')).o1?.on === 0);
    // the v1 build writes its whole star list to the inbox on each sync; nothing new: no bucket is written
    await O.sync(); const from = await mock.logLen(); await N.sync();
    const w = await mock.writes(from);
    check('once converged, the v1 build\'s re-sent stars write no bucket', !w.some(k => k.startsWith('feed_me.s.')), w.join(' '));
  });

  await scenario('2,000 full-text stars (G4): over HA\'s 4 MiB message cap in all, never in one message', async () => {
    await mock.reset({ users: { u1: profile([feed('f1', 'One')]) } }); // the mock's default cap: 4 MiB, as HA
    const A = await device('A', {});
    const N = 2000;
    // articles of about 20,000 characters of word-like text (it gzips about as well as real prose), starred before
    // accounts (no starChanged: the uploads are this check's business)
    const raw = await A.ev(N => {
      let x = 7; const rnd = () => { x = Math.imul(x ^ (x >>> 15), 0x2c1b3c6d) + 0x6d2b79f5 | 0; return (x >>> 0) / 4294967296; };
      const abc = 'etaoinshrdlcumwfgypbvkjxqz', vocab = Array.from({ length: 5000 }, () => Array.from({ length: 2 + Math.floor(rnd() * rnd() * 10) }, () => abc[Math.floor(rnd() * rnd() * 26)]).join(''));
      let total = 0;
      for (let i = 0; i < N; i++) {
        let html = '';
        while (html.length < 20000) html += '<p>' + Array.from({ length: 40 + Math.floor(rnd() * 60) }, () => vocab[Math.floor(rnd() * rnd() * 5000)]).join(' ') + '.</p>';
        T.art('big' + i, 'f1', { html, starred: true }); total += html.length;
      }
      return total;
    }, N);
    let t = Date.now();
    const r = await A.sync();
    const up = (Date.now() - t) / 1000, keys = await mock.keys('u1'), st = await mock.state();
    const buckets = Object.entries(keys).filter(([k]) => k.startsWith('feed_me.s.')), total = Object.values(keys).reduce((x, y) => x + y, 0);
    const biggest = Math.max(...buckets.map(([, n]) => n));
    console.log(`  ${N} stars, ${(raw / 1e6).toFixed(1)} MB of HTML: ${(total / 1e6).toFixed(2)} MB in HA (${buckets.length} bucket keys, the biggest ${(biggest / 1048576).toFixed(2)} MiB, profile ${(keys.feed_me / 1024).toFixed(1)} KB); uploaded in ${up.toFixed(1)} s`);
    check(`G4: ${N} full-text stars sync, all of them, without losing the connection`, !r.err && !st.log.some(l => l.startsWith('ws message too big')) && Object.values(st.users.u1.chunks).reduce((x, c) => x + c.n, 0) === N, `"${r.err}"`);
    check('G4: no message over the 3 MiB budget, though the whole is over 4 MiB', total > 4 * 1048576 && biggest < 3 * 1048576, `${(total / 1048576).toFixed(1)} MiB in all`);
    // a second device, fresh: every star, full text and all
    t = Date.now();
    const B = await device('B', { idle: 60000 });
    const down = (Date.now() - t) / 1000;
    const b = await B.ev(() => ({ n: [...S.articles.values()].filter(a => a.starred).length, html: S.articles.get('big1234')?.html, err: AC.err }));
    const a = await A.ev(() => S.articles.get('big1234').html);
    console.log(`  a fresh device opened and got them in ${down.toFixed(1)} s`);
    check(`a fresh device gets all ${N}, each with its full text`, b.n === N && b.html === a && !b.err, `${b.n} stars; ${b.html?.length} of ${a.length} characters ${b.err}`);
    // one more star: one bucket and the profile are written, nothing else
    const from = await mock.logLen();
    await A.ev(() => { T.art('one-more', 'f1', { html: '<p>One more</p>' }); T.star('one-more', true); });
    const r2 = await A.sync(), w = await mock.writes(from);
    check('one more star writes its bucket and the profile, no other bucket', !r2.err && w.length === 2 && w[0].startsWith('feed_me.s.') && w[1] === 'feed_me', w.join(' '));
    const from2 = await mock.logLen(); await B.sync(); await A.sync();
    const w2 = await mock.writes(from2);
    check('B picks it up by reading that bucket; then nothing is written', (await B.ev(() => S.articles.get('one-more')?.starred)) === true && !w2.length, w2.join(' '));
    const acct = await A.ev(() => T.account()), mb = (await A.ev(() => AC.stored)) / 1e6;
    check('Settings: "Stars: 2,001 · N MB in Home Assistant"', new RegExp(`Stars: 2,001 · ${mb.toFixed(1).replace('.', '\\.')} MB in Home Assistant`).test(acct), acct);
    check('Settings warns past 10 MB (and only then)', /Over 10 MB/.test(acct) === mb > 10, `${mb.toFixed(1)} MB`);
    console.log(`  Settings: ${acct.match(/Stars:[^.]*\.\d MB in Home Assistant/)?.[0]}`);
  });

  await scenario('one star too big for a message; a profile too big', async () => {
    await mock.reset({ users: { u1: profile([feed('f1', 'One')]) } });
    const A = await device('A', {});
    // 5 million random characters: gzipped and base64'd it's still over 4 MiB
    await A.ev(() => {
      const c = 'abcdefghijklmnopqrstuvwxyz0123456789'; let s = '';
      for (let i = 0; i < 5e6; i += 1000) s += Array.from({ length: 1000 }, () => c[Math.floor(Math.random() * 36)]).join('');
      T.art('huge', 'f1', { html: '<p>' + s + '</p>', text: 'A huge article' }); T.star('huge', true);
      T.art('small', 'f1', { html: '<p>Small</p>' }); T.star('small', true);
    });
    const r = await A.sync(), st = await mock.stars('u1'), log = (await mock.state()).log;
    check('the star syncs without its full text (title and summary kept); nothing loses the connection', !r.err && st.huge?.on === 1 && !st.huge.a.html && st.huge.a.title === 'Article huge' && st.small?.on === 1 && !log.some(l => l.startsWith('ws message too big')), `"${r.err}"`);
    // the profile itself over the budget: refused here with a clear error, not sent for HA to drop the connection
    const e = await A.ev(async () => { try { await pushSync({ v: 2, feeds: [], gone: {}, stars: {}, pad: 'x'.repeat(3.2e6) }); return ''; } catch (e) { return e.message; } });
    check('G4: a profile over the budget is refused with a clear size error, not a lost connection', /too big/.test(e) && !(await mock.state()).log.some(l => l.startsWith('ws message too big')), `"${e}"`);
    // and HA (the mock) does drop a message over 4 MiB, as the budget assumes
    const e2 = await A.ev(async () => { try { await haCall({ type: 'frontend/set_user_data', key: 'x', value: 'x'.repeat(4.3e6) }); return ''; } catch (e) { return e.message; } });
    check('the mock closes the socket over 4 MiB, as HA does (1009, message too big)', /connection/i.test(e2) && (await mock.state()).log.some(l => l.startsWith('ws message too big')), `"${e2}"`);
  });

  await scenario('plain http address', async () => {
    await mock.reset();
    const D = await device('D', { ha: '', user: '' });
    const r = await D.ev(async HA => {
      const connect = async url => { window.__haSet = ''; $('#toast').textContent = ''; T.account(); $('#s-ha-url').value = url; await accountAction('connect'); return { set: window.__haSet || '', toast: $('#toast').textContent }; };
      const out = { lan: await connect('http://192.168.1.20:8123'), loop: await connect(HA), https: await connect('https://ha.example:8443'), bare: await connect('homeassistant.local') };
      window.native.debug = false; out.release = await connect(HA); window.native.debug = true;
      return out;
    }, HA);
    check('G12: Connect refuses an http:// Home Assistant address, and says why', !r.lan.set && /https:\/\//.test(r.lan.toast), JSON.stringify(r.lan));
    check('G12: https, or no scheme (the app adds https://), is handed to the app', r.https.set === 'https://ha.example:8443' && r.bare.set === 'homeassistant.local', JSON.stringify([r.https, r.bare]));
    check('G12: loopback http (the mocks) only in a Debug build', r.loop.set === HA && !r.release.set && /https:\/\//.test(r.release.toast), JSON.stringify([r.loop, r.release]));
  });

  await scenario('a refused token refresh (G9)', async () => {
    await mock.reset({ users: { u1: profile([feed('f1', 'One')]) } });
    const A = await device('A', {});
    const signOuts = () => A.ev(() => window.__calls.filter(c => c.m === 'auth.signOut').length);
    await A.stub({ refresh: '403' }); // HA's IP ban, or a proxy: a 403 without invalid_grant
    const r = await A.ev(async () => { wsReset(); T.add('https://example.com/g9.xml', 'During the 403'); const r = await T.sync(); return { ...r, auth: !!AC.auth, acct: T.account() }; });
    check('G9: a 403 on refresh leaves you signed in, the error in Settings', !!r.err && r.auth && /Couldn't sync: Home Assistant refused/.test(r.acct) && !(await signOuts()), r.acct);
    await A.stub({ refresh: 'auth' }); // an auth error the app kept the session through (HA refused a fresh token, say)
    const r2 = await A.ev(async () => { wsReset(); const r = await T.sync(); return { ...r, auth: !!AC.auth }; });
    check('G9: an auth error while the app still holds the session doesn\'t sign you out', !!r2.err && r2.auth && !(await signOuts()), r2.err);
    await A.stub({ refresh: '' });
    const r3 = await A.sync();
    check('G9: once refreshing works again, the change goes out', !r3.err && (await mock.doc('u1')).feeds.some(f => f.title === 'During the 403'), r3.err);
    await A.stub({ refresh: 'invalid_grant' }); // HA says the refresh token is no good: the app ended the session
    const r4 = await A.ev(async () => { wsReset(); await T.sync(); return { auth: !!AC.auth, acct: T.account(), toast: $('#toast').textContent }; });
    check('G9: invalid_grant (the session is over) signs you out, asking to sign in again', !r4.auth && /Not signed in/.test(r4.acct) && /Sign in again/.test(r4.toast), r4.acct);
  });

  await scenario('sync status: Settings, Sync now, the overdue line', async () => {
    await mock.reset({ users: { u1: profile([feed('f1', 'One')]) } });
    const A = await device('A', {});
    const acct = () => A.ev(() => T.account());
    let a = await acct();
    check('Settings: when sync last got through, nothing waiting, Sync now', /Last synced: just now/.test(a) && /Nothing waiting to sync/.test(a) && await A.ev(() => !!$('#s-account [data-acct="syncnow"]')), a);
    await mock.config({ down: 'u1' }); // away from home
    await A.ev(() => { T.add('https://example.com/w1.xml', 'Away one'); T.art('w2', 'f1'); T.star('w2', true); clearTimeout(syncTimer); syncTimer = null; });
    await A.ev(() => accountAction('syncnow'));
    a = await acct();
    check('Settings: the changes waiting, and the last error with when', /2 changes waiting to sync/.test(a) && /Last error, just now: (Can't reach|Lost the connection)/.test(a) && /Last synced: just now/.test(a), a);
    await A.reload();
    check('the outbox outlives a relaunch', /2 changes waiting to sync/.test(await acct()));
    await mock.config({ down: '' }); // home again
    await A.ev(async () => { syncRetry.ok(); $('#s-account [data-acct="syncnow"]').click(); await new Promise(r => setTimeout(r, 50)); while (AC.busy) await AC.busy; });
    a = await acct();
    const doc = await mock.doc('u1'), st = await mock.stars('u1');
    check('Sync now sends what waited; nothing waits, the error stays dated in Settings', doc.feeds.some(f => f.title === 'Away one') && st.w2?.on === 1 && /Nothing waiting to sync/.test(a) && /Last error, /.test(a), a);
    const due = await A.ev(() => {
      const show = h => { S.settings.syncWarnH = h; renderSyncDue(); return $('#sync-due').hidden ? '' : $('#sync-due').textContent; };
      lsSet(SYNC_LOG, { ...syncLog(), ok: Date.now() - 25 * 3600e3, since: 0 });
      const out = { def: show(24), h6: show(6), d3: show(72), off: show(0) };
      S.settings.syncWarnH = 24; T.account();
      out.opts = $$('#s-sync-warn option').map(o => (o.selected ? '*' : '') + o.textContent).join(',');
      return out;
    });
    check('a last sync 25 h ago: a quiet "Last synced 1 day ago" under the feeds (24 h, the default; and 6 h)', due.def === 'Last synced 1 day ago' && due.h6 === due.def, JSON.stringify(due));
    check('…not with 3 days, nor off', !due.d3 && !due.off, JSON.stringify(due));
    check('Settings: the threshold is 6 h, 12 h, 24 h (chosen), 3 d, 7 d or never', due.opts === '6 hours,12 hours,*24 hours,3 days,7 days,Never', due.opts);
    await A.sync();
    check('a sync that gets through takes the line away', await A.ev(() => $('#sync-due').hidden));
  });

  await scenario('leaving the screen and coming back (onVisibility: #41, #59, #67)', async () => {
    await mock.reset({ users: { u1: profile([feed('f1', 'One')]) } });
    const A = await device('A', {});
    const order = await A.ev(async () => {
      const seen = [], wrap = (name, real) => function (...a) { seen.push(name); return real.apply(this, a); };
      // what each step calls, recorded in order (refreshAll and homeTick only recorded: no feeds to fetch here)
      savePos = wrap('savePos', savePos); ytSavePos = wrap('ytSavePos', ytSavePos); flush = wrap('flush', flush);
      savePlace = wrap('savePlace', savePlace); syncKeepAlive = wrap('syncKeepAlive', syncKeepAlive); sendSnapshot = wrap('sendSnapshot', sendSnapshot);
      syncNudge = wrap('syncNudge', syncNudge); renderSyncDue = wrap('renderSyncDue', renderSyncDue);
      refreshAll = async () => { seen.push('refreshAll'); }; homeTick = async () => { seen.push('homeTick'); };
      const set = hidden => { Object.defineProperty(document, 'hidden', { configurable: true, get: () => hidden }); document.dispatchEvent(new Event('visibilitychange')); };
      T.edit('f1', { title: 'Renamed before leaving' }); // a change waiting to sync (its timer running)
      snapTimer = setTimeout(() => {}, 1e6); // a widget snapshot due
      set(true); const leave = seen.splice(0);
      while (AC.busy) await AC.busy;
      S.lastRefresh = 0; AC.last = 0; // a stale refresh, a sync not heard from for a while
      await new Promise(r => setTimeout(r, 50)); seen.length = 0; // (what the sync above called as it ended)
      set(false); const back = seen.splice(0);
      delete document.hidden; while (AC.busy) await AC.busy;
      return { leave, back };
    });
    check('leaving: positions, then flush (#41) and the list\'s place, then the sync held awake (#59), then the widgets',
      order.leave.join() === 'savePos,ytSavePos,flush,savePlace,syncKeepAlive,sendSnapshot', order.leave.join());
    check('…and the change went out', (await mock.doc('u1')).feeds.some(f => f.title === 'Renamed before leaving'));
    check('coming back: the stale refresh, the sync nudge (#59), Home (#67), the last-synced line',
      order.back.join() === 'refreshAll,syncNudge,homeTick,renderSyncDue', order.back.join());
  });

  // These wait (5 to 15 s each) for something to happen on its own, so they run side by side, one person each.
  await scenario('waiting: Decide later, offline and back, a hung HA', async () => {
    await mock.reset({ users: { u1: profile([feed('f1', 'One')]), u2: profile([feed('b1', 'Ben feed')]) }, system: starter });
    const [sam, ben, own] = [await device('Sam', { user: 'u3' }), await device('Ben', { user: 'u2' }), await device('owner', {})];
    await Promise.all([
      (async () => {
        const w = await sam.ev(() => ({ open: $('#dlg-welcome').open, title: $('#w-title').textContent, intro: $('#w-intro').textContent }));
        check('Sam (not an admin, empty profile) gets the welcome sheet', w.open && /Sam/.test(w.title));
        check('G13: a non-admin reads the household starter list an admin set', /Test Person/.test(w.intro));
        check('Sam has no "starter feeds" control', !/Starter feeds/.test(await sam.ev(() => T.account())));
        await sam.page.click('#dlg-welcome [aria-label="Decide later"]');
        await sam.ev(() => T.add('https://example.com/sam.xml', 'Sam by hand'));
        const got = await waitFor(async () => (await mock.doc('u3'))?.feeds?.some(f => f.title === 'Sam by hand'), 5000);
        check('G5: after "Decide later", a feed added by hand reaches HA within 5 s', !!got);
      })(),
      (async () => {
        // the phone leaves home: offline events from WebKit, and HA out of reach for Ben (setOffline alone doesn't
        // stop WebKit reaching 127.0.0.1)
        await ben.ctx.setOffline(true); await mock.config({ down: 'u2' });
        await ben.ev(() => T.add('https://example.com/off.xml', 'Added offline'));
        const t = Date.now(), r = await ben.sync();
        check('offline: the sync fails with an error within 15 s', !!r.err && Date.now() - t < 15e3, `"${r.err}"`);
        const a = await ben.ev(() => T.account());
        check('offline: Settings shows it, and the change waiting', /Couldn't sync/.test(a) && /1 change waiting to sync/.test(a), a);
        await mock.config({ down: '' }); await ben.ctx.setOffline(false);
        const got = await waitFor(async () => (await mock.doc('u2')).feeds.some(f => f.title === 'Added offline'), 5000);
        check('G1: back online, the offline change reaches HA within 5 s on its own', !!got);
        check('…and nothing waits any more', await waitFor(() => ben.ev(() => !AC.busy && /Nothing waiting to sync/.test(T.account())), 3000));
      })(),
      (async () => {
        await mock.config({ hang: 'u1' }); // HA takes the owner's commands and never answers
        await own.ev(() => { T.add('https://example.com/hung.xml', 'Hung'); clearTimeout(syncTimer); syncTimer = null; sync(); });
        const t = Date.now(), done = () => own.ev(() => !AC.busy && AC.err && /Couldn't sync/.test(T.account()) && AC.err);
        const err = await waitFor(done, 15000, 250);
        check('G1: a hung HA ends in an error in Settings within 15 s', !!err, `"${err || 'still syncing'}" after ${((Date.now() - t) / 1000).toFixed(1)} s`);
        await mock.config({ hang: '' });
        const r = await own.sync();
        check('once HA answers again, the next sync delivers the change', !r.err && (await mock.doc('u1')).feeds.some(f => f.title === 'Hung'), r.err);
      })(),
    ]);
  });

  await browser.close();
} catch (e) {
  check('harness ran', false, e.stack);
} finally {
  mockProc.kill();
}

const secs = (Date.now() - t0) / 1000;
console.log('\n| result | scenario check |\n|---|---|');
for (const r of rows) console.log(`| ${r.kind} | ${r.name} |`);
const n = k => rows.filter(r => r.kind.startsWith(k)).length;
console.log(`\n${n('pass')} passed, ${n('xfail')} expected failures, ${n('XPASS')} unexpected passes, ${failed} failed, in ${secs.toFixed(1)} s`);
if (xpassed) console.log(`!!!!! ${xpassed} expectFail check(s) now pass: turn them into check() calls.`);
// a time budget, not a correctness check: on a busy Mac (simulators running) it can run long, so it only warns
if (secs > 60) console.log(`WARN took ${secs.toFixed(0)} s (budget 60 s)`);
process.exit(failed || (xpassed && process.env.STRICT === '1') ? 1 : 0);

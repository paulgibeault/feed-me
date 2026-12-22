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

const require = createRequire(import.meta.url);
const { webkit } = require('playwright');
const here = dirname(fileURLToPath(import.meta.url)), root = resolve(here, '..');
const t0 = Date.now();
const PORT = +process.env.HA_PORT || 8243;
const HA = `http://127.0.0.1:${PORT}`;
const APP = 'http://feedme.test'; // the page, served by the route below (no second server, no second port)
// An older build, for the format scenario: index.html as it was before the sync format grew (#58), from git.
const OLD_BUILD = 'ab8c8c2';
let oldHtml = null; try { oldHtml = execFileSync('git', ['-C', root, 'show', `${OLD_BUILD}:index.html`], { maxBuffer: 64 << 20 }); } catch {}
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
};
const feed = (id, title, extra = {}) => ({ id, url: `https://example.com/${id}.xml`, title, folder: '', siteUrl: '', at: 1000, fat: 1000, pat: 0, prat: 0, ...extra });
const profile = (feeds, extra = {}) => ({ v: 1, at: 1000, feeds, gone: {}, stars: {}, ...extra });
const starter = { starter: [{ url: 'https://example.com/s1.xml', title: 'Starter one', folder: 'Home', siteUrl: '' },
  { url: 'https://example.com/s2.xml', title: 'Starter two', folder: 'Home', siteUrl: '' }], by: 'Test Person', at: 1000 };
const waitFor = async (fn, ms, step = 100) => { const end = Date.now() + ms; for (;;) { const v = await fn(); if (v || Date.now() > end) return v; await new Promise(r => setTimeout(r, step)); } };

// --- the stubbed app: what WebViewController injects, reduced to the auth bridge ---
// window.native.ha and the signed-in user come from localStorage '__stub' over the device's defaults, so a test can
// "connect" or "switch person" and reload, as the app does. ha.set records the address and accepts it, as Auth.swift's
// normalize does today (http included); if H3 moves the https-only rule into the app, mirror it here.
function stub(def) {
  const cfg = () => ({ ...def, ...JSON.parse(localStorage.getItem('__stub') || '{}') });
  const on = {};
  window.__calls = [];
  window.native = {
    caps: ['auth'],
    get ha() { return cfg().ha; },
    async call(m, a = {}) {
      window.__calls.push({ m, a }); const c = cfg();
      if (m === 'auth.state') return { signedIn: !!(c.ha && c.user), ha: c.ha };
      if (m === 'auth.token' || m === 'auth.signIn') {
        if (!c.ha || !c.user) throw new Error('AUTH: Not signed in');
        return { access_token: 'tok-' + c.user, expires: Date.now() + 3600e3 };
      }
      if (m === 'auth.signOut') return {};
      if (m === 'ha.set') { window.__haSet = a.url; return {}; }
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
    async sync() {
      clearTimeout(syncTimer); syncTimer = null;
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
      const f = join(root, decodeURIComponent(u.pathname));
      if (!f.startsWith(root) || !existsSync(f) || u.pathname === '/') return route.fulfill({ status: 404, body: '' });
      const type = { '.html': 'text/html', '.js': 'text/javascript', '.json': 'application/json', '.svg': 'image/svg+xml', '.png': 'image/png' }[extname(f)] || 'application/octet-stream';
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
    async open() { await page.goto(APP + (def.old ? '/index-old.html' : '/index.html')); await this.idle(); return this; },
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
    await A.ev(() => { T.art('s1', 'f1', { html: '<p>Full <b>text</b> of the starred one</p>' }); T.star('s1', true); });
    await A.sync(); await B.sync();
    const b = await B.ev(() => { const a = S.articles.get('s1'); return a && { starred: a.starred, title: a.title, html: a.html }; });
    check('a star on A shows on B, which never fetched the article', b?.starred === true && b.title === 'Article s1');
    check('the snapshot carries the article\'s text', /Full <b>text<\/b>/.test(b?.html || ''));
    await B.ev(() => T.star('s1', false)); await B.sync(); await A.sync();
    const doc = await mock.doc('u1');
    check('an unstar on B reaches A, and HA keeps it as a dated tombstone', (await A.ev(() => S.articles.get('s1').starred)) === false && doc.stars.s1?.on === 0);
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
    await A.ev(() => T.add('https://example.com/fd.xml', 'Dropped'));
    const r = await A.sync();
    check('the failure is reported', /connection|reach/i.test(r.err), `"${r.err}"`);
    check('Settings shows it', /Couldn't sync/.test(await A.ev(() => T.account())));
    await mock.config({ drop_on: '' });
    const r2 = await A.sync();
    check('the next sync delivers the change', !r2.err && (await mock.doc('u1')).feeds.some(f => f.title === 'Dropped'), `"${r2.err}"`);
  });

  await scenario('people stay separate; switching person on one device', async () => {
    await mock.reset({ users: { u1: profile([feed('f1', 'Owner feed')]), u2: profile([feed('b1', 'Ben feed')]) } });
    const [A, Bn] = [await device('owner', {}), await device('ben', { user: 'u2' })];
    await A.ev(() => T.add('https://example.com/o2.xml', 'Owner second')); await A.sync();
    check('Ben\'s device and profile don\'t get the owner\'s feeds', ids(await Bn.feeds()) === 'b1' && ids((await mock.doc('u2')).feeds) === 'b1');
    // Settings → Sign out (confirmed), then Ben signs in with the sign-in sheet. closeWs: the sheet took longer than
    // the socket's 20 s idle, so the next sync opens a new one.
    const switchTo = (d, user, closeWs) => d.ev(async () => { window.askConfirm = async () => true; await accountAction('signout'); }).then(() => d.stub({ user }))
      .then(() => d.ev(async closeWs => {
        window.__asked = 0; window.askConfirm = async () => { window.__asked++; return true; };
        if (closeWs) { try { (await wsP)?.close(); } catch {} for (let i = 0; wsP && i < 100; i++) await new Promise(r => setTimeout(r, 20)); }
        await haNativeSignIn(); await T.sync();
        return { user: AC.user?.name, err: AC.err };
      }, closeWs));
    // the owner's phone: something read, and a change still waiting for its 2 s sync, then Ben signs in on it
    await A.ev(() => { T.art('r1', 'f1', { read: true }); T.add('https://example.com/pending.xml', 'Pending'); clearTimeout(syncTimer); syncTimer = null; });
    const sw = await switchTo(A, 'u2', true);
    const fa = await A.feeds();
    check('after the switch the device shows Ben\'s feeds only', sw.user === 'Ben' && ids(fa) === 'b1', `${sw.user}: ${ids(fa)} ${sw.err}`);
    const owner = (await mock.doc('u1')).feeds.map(f => f.title);
    expectFail('G2', 'the owner\'s pending change is pushed before the device switches', owner.includes('Pending'), `owner's HA: ${owner.join(', ')}`);
    expectFail('G2', 'the person is asked before local state is discarded', (await A.ev(() => window.__asked)) > 0);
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
    expectFail('G2', 'a failed fetch of the new profile leaves the device\'s data alone', fd.length > 0, `${fd.length} feeds left`);
  });

  await scenario('a feed starred while no Home Assistant is connected', async () => {
    const old = Date.now() - 3600e3;
    await mock.reset({ users: { u1: profile([feed('f1', 'One')], { stars: { x1: { on: 1, at: old, a: { feedId: 'f1', title: 'Article x1', link: 'https://example.com/a/x1', date: old, text: 'x' } } } }) } });
    const D = await device('D', { ha: '', user: '' });
    await D.ev(() => { T.add('https://example.com/f1.xml', 'One'); const f = S.feeds[0]; f.id = 'f1'; saveFeeds(); T.art('x1', 'f1', { starred: true }); });
    await D.ev(() => { T.star('x1', false); flush(); }); // unstarred an hour after the star in HA, with no HA
    await D.stub({ ha: HA, user: 'u1' }); // connect and sign in: the app reloads the page
    await D.reload();
    const st = await D.ev(() => S.articles.get('x1')?.starred), doc = await mock.doc('u1');
    expectFail('G11', 'the later unstar wins over HA\'s older star', st === false && doc.stars.x1?.on === 0, `starred=${st}, HA on=${doc.stars.x1?.on}`);
  });

  await scenario('a profile from a newer build', async () => {
    await mock.reset({ users: { u1: profile([feed('f1', 'One', { fut: 'keep me' }), feed('f2', 'Two')], { x_future: { readSince: 123 } }) } });
    const A = await device('A', {});
    const r1 = await A.ev(() => { T.edit('f1', { title: 'One renamed' }); return T.sync(); }); // this device's f1 is now the newer
    const d1 = await mock.doc('u1');
    check('the write went through', !r1.err && titleOf(d1.feeds, 'f1') === 'One renamed', r1.err);
    check('G3: an unknown top-level key survives an older build\'s write', d1.x_future?.readSince === 123);
    check('G3: an unknown field of a feed this build changed survives its write', d1.feeds.find(f => f.id === 'f1')?.fut === 'keep me');
    check('a v1 profile stays v1 (nothing here needs a bump)', d1.v === 1);
    check('Settings says nothing about updating for a v1 profile', !/Update Feed Me/.test(await A.ev(() => T.account())));
    await mock.reset({ users: { u1: profile([feed('f1', 'One')], { v: 2, x_future: { readSince: 123 } }) } });
    await A.reload();
    const r2 = await A.ev(() => { T.edit('f1', { title: 'One renamed again' }); return T.sync(); });
    const d2 = await mock.doc('u1');
    check('the v2 profile was read', !r2.err, r2.err);
    check('G3: a v2 profile is not overwritten wholesale by a v1 build', d2.v === 2 && d2.x_future?.readSince === 123, `v=${d2.v}`);
    check('the known fields still merge into it', titleOf(d2.feeds, 'f1') === 'One renamed again');
    check('Settings says "Update Feed Me to sync"', /Update Feed Me to sync/.test(await A.ev(() => T.account())));
    check('a debug line gives the profile\'s size', A.logs.some(l => /^Feed Me sync: profile [\d.]+ KB, 2 feeds, 0 stars, v2 \(from a newer Feed Me/.test(l)), A.logs.filter(l => /Feed Me sync/.test(l)).pop());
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
    await N.sync();
    const d0 = await mock.doc('u1');
    check('this build migrates a v1 profile: each feed gets ft, dated from its at, v stays 1', d0.v === 1 && d0.feeds.every(f => f.ft?.title === 1000 && f.ft?.url === 1000) && ids(d0.feeds) === 'f1,f2', JSON.stringify(d0.feeds[0]));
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
  });

  await scenario('a profile over HA\'s 4 MiB message cap', async () => {
    await mock.reset({ users: { u1: profile([feed('f1', 'One')]) } }); // the mock's default cap: 4 MiB, as HA
    const A = await device('A', {});
    const N = 560;
    const size = await A.ev(N => {
      const body = '<p>' + 'Long-form text. '.repeat(490) + '</p>'; // just under the 8,000-character snapshot cap
      // starred without starChanged (as before accounts): mergeSync still snapshots them all, and the 4 MB of
      // snapshots stay out of localStorage, whose quota is #41's business, not this check's
      for (let i = 0; i < N; i++) T.art('big' + i, 'f1', { html: body, starred: true });
      return JSON.stringify(mergeSync(null)).length;
    }, N);
    const r = await A.sync(), st = await mock.state();
    console.log(`  ${N} long stars: a ${(size / 1048576).toFixed(2)} MiB profile; sync said "${r.err}"`);
    check('the mock closed the socket as HA does (1009, message too big)', size > 4 * 1048576 && st.log.some(l => l.startsWith('ws message too big')));
    expectFail('G4', `${N} long-form stars still sync (snapshots bounded under the cap)`, !r.err && Object.keys(st.users.u1.stars).length === N, `${(size / 1048576).toFixed(2)} MiB`);
    expectFail('G4', 'a profile over 4 MiB doesn\'t lose the connection (refused with a clear size error instead)', !/connection|reach/i.test(r.err), `"${r.err}"`);
  });

  await scenario('plain http address', async () => {
    await mock.reset();
    const D = await device('D', { ha: '', user: '' });
    const r = await D.ev(async () => { T.account(); $('#s-ha-url').value = 'http://192.168.1.20:8123'; await accountAction('connect'); return window.__haSet || ''; });
    expectFail('G12', 'Connect refuses an http:// Home Assistant address', !/^http:/i.test(r), `handed "${r}" to the app`);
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
        expectFail('G5', 'after "Decide later", a feed added by hand reaches HA within 5 s', !!got);
      })(),
      (async () => {
        // the phone leaves home: offline events from WebKit, and HA out of reach for Ben (setOffline alone doesn't
        // stop WebKit reaching 127.0.0.1)
        await ben.ctx.setOffline(true); await mock.config({ down: 'u2' });
        await ben.ev(() => T.add('https://example.com/off.xml', 'Added offline'));
        const r = await ben.sync();
        check('offline: the sync fails with an error', !!r.err, `"${r.err}"`);
        check('offline: Settings shows it', /Couldn't sync/.test(await ben.ev(() => T.account())));
        await mock.config({ down: '' }); await ben.ctx.setOffline(false);
        const got = await waitFor(async () => (await mock.doc('u2')).feeds.some(f => f.title === 'Added offline'), 5000);
        expectFail('G1', 'back online, the offline change reaches HA within 5 s on its own', !!got);
        const r2 = await ben.sync();
        check('the next sync delivers it', !r2.err && (await mock.doc('u2')).feeds.some(f => f.title === 'Added offline'));
      })(),
      (async () => {
        await mock.config({ hang: 'u1' }); // HA takes the owner's commands and never answers
        await own.ev(() => { T.add('https://example.com/hung.xml', 'Hung'); clearTimeout(syncTimer); syncTimer = null; sync(); });
        const t = Date.now(), done = () => own.ev(() => !AC.busy && AC.err && /Couldn't sync/.test(T.account()) && AC.err);
        const err = await waitFor(done, 15000, 250);
        expectFail('G1', 'a hung HA ends in an error in Settings within 15 s (S3)', !!err, `"${err || 'still syncing'}"`);
        const late = err || await waitFor(done, 7000, 250); // #44: each request gets WS_REPLY (20 s)
        check('a hung HA ends in an error in Settings within 22 s (#44 reply timeout)', !!late, `"${late || 'still syncing'}" after ${((Date.now() - t) / 1000).toFixed(1)} s`);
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
if (secs > 60) { console.log('FAIL took over 60 s'); failed++; }
process.exit(failed || (xpassed && process.env.STRICT === '1') ? 1 : 0);

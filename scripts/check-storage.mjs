#!/usr/bin/env node
// Checks that storage failures, hung calls and busy refreshes don't wedge the page (issues #41, #44), in WebKit
// (390x844 mobile viewport):
//  - a QuotaExceededError from localStorage (saveFeeds) or any other throw inside a refresh still ends it: the next
//    refresh runs and the spinner stops
//  - a failed startup shows the error screen with a Reload button, not a blank page
//  - an aborted IndexedDB write keeps its articles dirty, and the next flush (on its own, after a backoff) writes them
//  - a lost IndexedDB connection is reopened before the retry
//  - IndexedDB failing to open says so once
//  - a bridge call the app never answers times out (a hung icon.save frees its slot); so does a silent Home
//    Assistant (connecting, and a request): sync's AC.busy clears
//  - feeds asked for during a refresh (Try again, Refresh this feed) run when it ends; Try again doesn't stay disabled
//  - a bad date in a synced star doesn't break the list; NativeAudio.play() only unpauses once the app has played;
//    the skipped-downloads list is capped at 1,000 in memory and in storage alike
//  - refresh at scale (#48): unchanged articles aren't written again (until lastSeen is a day old), prune allows for
//    that day, renders during a refresh are spaced out, and Manage, Shows and pairing agree on a feed's kind
//  - SANITIZE_V (#46): hostile HTML an older sanitize() let through into stored and starred articles is cleaned in
//    the background after a bump (from raw where kept; saved pictures kept), an article opened first is cleaned
//    before it's shown, star snapshots from Home Assistant are cleaned as read, and none of it runs
//  - the app's own paths (#49): a feed through the app's fetch (a stubbed window.native), and the start-up
//    migrations (feedme.schema)
//
//   NODE_PATH=<a node_modules with playwright> node scripts/check-storage.mjs
//
// Exits non-zero if a check fails.
import { createRequire } from 'node:module';
import { spawn } from 'node:child_process';
import { fileURLToPath } from 'node:url';
import { dirname, join, resolve } from 'node:path';

const require = createRequire(import.meta.url);
const { webkit } = require('playwright');
const here = dirname(fileURLToPath(import.meta.url)), root = resolve(here, '..');

const PORT = 8241 + Math.floor(Math.random() * 18);
const server = spawn('python3', [join(root, 'ios/scripts/range_serve.py'), root, String(PORT)], { stdio: 'ignore' });
let failed = 0;
const check = (name, ok, extra = '') => { console.log(`${ok ? 'ok  ' : 'FAIL'} ${name}${extra ? ' — ' + extra : ''}`); if (!ok) failed++; };
const url = `http://127.0.0.1:${PORT}/index.html`;

try {
  await new Promise(r => setTimeout(r, 700));
  const browser = await webkit.launch();
  const opts = { viewport: { width: 390, height: 844 }, isMobile: true, hasTouch: true, deviceScaleFactor: 3 };
  const open = async (init) => {
    const ctx = await browser.newContext(opts), page = await ctx.newPage(), errors = [];
    page.on('pageerror', e => errors.push(e.message));
    if (init) await page.addInitScript(init);
    await page.goto(url);
    return { ctx, page, errors };
  };

  // 1. refresh with localStorage full
  {
    const { ctx, page, errors } = await open();
    await page.waitForFunction(() => typeof S !== 'undefined' && S.ready);
    const r = await page.evaluate(async () => {
      S.feeds = [{ id: 'q1', url: 'https://example.com/feed.xml', title: 'Q', folder: '', error: '' }]; buildFeedMap();
      let calls = 0;
      refreshFeed = async f => { calls++; f.lastFetched = Date.now(); f.error = ''; return 0; };
      const realSet = Storage.prototype.setItem;
      Storage.prototype.setItem = function () { throw new DOMException('The quota has been exceeded.', 'QuotaExceededError'); };
      let threw = '';
      try { await refreshAll(S.feeds, { quiet: true }); } catch (e) { threw = e.name; }
      const after1 = { refreshing: S.refreshing, spin: $('#btn-refresh').classList.contains('spin'), calls };
      await new Promise(r => setTimeout(r, 50)); const toast1 = $('#toast').textContent;
      await refreshAll(S.feeds, { quiet: true });
      const after2 = { refreshing: S.refreshing, calls };
      Storage.prototype.setItem = realSet;
      // and anything else that throws inside the refresh window (the old code left S.refreshing on)
      const realPrune = prune; let once = true;
      prune = () => { if (once) { once = false; throw new Error('boom'); } return realPrune(); };
      let threw2 = '';
      try { await refreshAll(S.feeds, { quiet: true }); } catch (e) { threw2 = e.message; }
      const after3 = { refreshing: S.refreshing, spin: $('#btn-refresh').classList.contains('spin') };
      await refreshAll(S.feeds, { quiet: true });
      prune = realPrune;
      await new Promise(r => setTimeout(r, 900));
      const bar = $('#progress i');
      return { threw, toast1, after1, after2, threw2, after3, calls, bar: { o: bar.style.opacity, w: bar.style.width }};
    });
    check('quota error in saveFeeds: the refresh ends (no throw, spinner off)', !r.threw && !r.after1.refreshing && !r.after1.spin && r.after1.calls === 1, JSON.stringify(r.after1) + (r.threw ? ' threw ' + r.threw : ''));
    check('quota error in saveFeeds: the next refresh runs', r.after2.calls === 2 && !r.after2.refreshing, `${r.after2.calls} fetches`);
    check('quota error: a toast says storage may be full', /storage may be full/.test(r.toast1), r.toast1);
    check('a throw inside the refresh window still ends it', r.threw2 === 'boom' && !r.after3.refreshing && !r.after3.spin, JSON.stringify(r.after3));
    check('...and the refresh after it runs, progress bar cleared', r.calls === 4 && r.bar.o === '0', `${r.calls} fetches, bar ${JSON.stringify(r.bar)}`);
    check('no page errors (refresh)', errors.length === 0, errors.join(' | '));
    await ctx.close();
  }

  // 2. a forced IndexedDB abort keeps the ids dirty; the next flush writes them
  {
    const { ctx, page, errors } = await open();
    await page.waitForFunction(() => typeof S !== 'undefined' && S.ready);
    const r = await page.evaluate(async () => {
      const mk = id => ({ id, feedId: 'f', title: id, link: 'https://example.com/' + id, date: Date.now(), read: false, added: Date.now(), lastSeen: Date.now(), html: '', text: '', raw: '' });
      const a = mk('f:a'), b = mk('f:b');
      S.articles.set(a.id, a); S.articles.set(b.id, b); markDirty(a); markDirty(b);
      await flush(); // stored, unread
      const realPut = IDBObjectStore.prototype.put;
      let aborts = 0;
      IDBObjectStore.prototype.put = function (...x) { const q = realPut.apply(this, x); if (!aborts++) this.transaction.abort(); return q; };
      a.read = true; b.starred = true; markDirty(a); markDirty(b);
      const ok1 = await flush();
      const dirty = [...S.dirty].sort(), fails = DB.fails;
      IDBObjectStore.prototype.put = realPut;
      const stored1 = (await DB.all()).find(x => x.id === 'f:a');
      // no flush called here: the retry is scheduled on its own (1 s after the first failure)
      await new Promise(r => setTimeout(r, 1600));
      const all = await DB.all(), g = id => all.find(x => x.id === id);
      // a delete in a failed write is tried again too
      IDBObjectStore.prototype.delete = (d => function (...x) { const q = d.apply(this, x); this.transaction.abort(); IDBObjectStore.prototype.delete = d; return q; })(IDBObjectStore.prototype.delete);
      S.articles.delete('f:b');
      const ok3 = await DB.write([], ['f:b']);
      const pendingDel = DB.dels.has('f:b');
      await flush();
      const gone = !(await DB.all()).some(x => x.id === 'f:b');
      return { ok1, dirty, fails, stored1Read: stored1?.read, aRead: g('f:a')?.read, bStar: g('f:b')?.starred, after: [...S.dirty], failsAfter: DB.fails, ok3, pendingDel, gone };
    });
    check('IDB abort: DB.write resolves false, ids stay dirty', r.ok1 === false && r.dirty.join() === 'f:a,f:b' && r.fails === 1 && r.stored1Read === false, JSON.stringify({ ok: r.ok1, dirty: r.dirty, fails: r.fails }));
    check('IDB abort: the retry flush (after its backoff) writes them', r.aRead === true && r.bStar === true && r.after.length === 0 && r.failsAfter === 0, JSON.stringify({ aRead: r.aRead, bStar: r.bStar, dirty: r.after, fails: r.failsAfter }));
    check('IDB abort: a failed delete is retried on the next flush', r.ok3 === false && r.pendingDel && r.gone);
    // a lost connection (WebKit closes it after time in the background): the retry reopens the database first
    const l = await page.evaluate(async () => {
      const a = S.articles.get('f:a'), old = DB.db;
      old.close(); // transaction() now throws InvalidStateError, as on a dropped connection
      a.read = false; markDirty(a);
      const ok1 = await flush(), lost = DB.lost, dirty = S.dirty.has('f:a');
      await new Promise(r => setTimeout(r, 1600)); // the backoff retry, on its own
      return { ok1, lost, dirty, reopened: !!DB.db && DB.db !== old, stored: (await DB.all()).find(x => x.id === 'f:a')?.read, after: S.dirty.size, lostAfter: DB.lost };
    });
    check('IDB lost connection: the write fails and keeps its ids, marked lost', l.ok1 === false && l.lost && l.dirty, JSON.stringify(l));
    check('IDB lost connection: the retry reopens the database and writes them', l.reopened && l.stored === false && l.after === 0 && !l.lostAfter);
    check('no page errors (IDB)', errors.length === 0, errors.join(' | '));
    await ctx.close();
  }

  // 3. startup failure: the error screen, not a blank page
  {
    const { ctx, page, errors } = await open(() => {
      const get = Storage.prototype.getItem;
      Storage.prototype.getItem = function (k) { if (k === 'feedme.picked') throw new DOMException('The operation is insecure.', 'SecurityError'); return get.call(this, k); };
    });
    const shown = await page.waitForSelector('#fatal', { timeout: 5000 }).then(() => true, () => false);
    const r = shown ? await page.evaluate(() => ({ text: $('#fatal').innerText, btn: $('#fatal button')?.textContent, visible: $('#fatal').getBoundingClientRect().height > 0, bg: getComputedStyle($('#fatal')).backgroundColor })) : {};
    check('startup failure shows the error screen', shown && r.visible && /couldn.t start/.test(r.text) && /insecure/.test(r.text), (r.text || 'none').replace(/\s+/g, ' '));
    check('error screen has a Reload button that reloads', shown && r.btn === 'Reload' && await Promise.all([page.waitForEvent('load', { timeout: 5000 }).then(() => true, () => false), page.click('#fatal button')]).then(([x]) => x));
    check('no uncaught page errors (startup)', errors.length === 0, errors.join(' | '));
    await ctx.close();
  }

  // 4. IndexedDB unavailable: the app runs from memory and says so once
  {
    const { ctx, page, errors } = await open(() => { IDBFactory.prototype.open = () => { throw new DOMException('no', 'UnknownError'); }; });
    await page.waitForFunction(() => typeof S !== 'undefined' && S.ready);
    const r = await page.evaluate(() => ({ failed: DB.failed, toast: $('#toast').textContent, show: $('#toast').classList.contains('show') }));
    check('IndexedDB unavailable: a toast says so', r.failed && r.show && /can't be saved/.test(r.toast), r.toast);
    check('no page errors (no IDB)', errors.length === 0, errors.join(' | '));
    await ctx.close();
  }

  // 5. an unhandled rejection after startup: a toast with Reload
  {
    const { ctx, page, errors } = await open();
    await page.waitForFunction(() => typeof S !== 'undefined' && S.ready);
    await page.evaluate(() => { Promise.reject(new Error('stray failure')); });
    await page.waitForTimeout(300);
    const r = await page.evaluate(() => ({ toast: $('#toast').textContent, btn: $('#toast button')?.textContent, fatal: !!$('#fatal') }));
    check('unhandled rejection: a toast with Reload, the page stays', /stray failure/.test(r.toast) && r.btn === 'Reload' && !r.fatal, r.toast);
    await ctx.close();
  }

  // 6. timeouts: a stub bridge whose icon.save never answers, and Home Assistant sockets that never answer
  {
    const { ctx, page, errors } = await open(() => {
      window.__bridge = { calls: [], play: 'ok' };
      const answer = (m, a) => {
        window.__bridge.calls.push(m);
        if (m === 'icon.save' || m === 'never') return new Promise(() => {});
        if (m === 'fetch') return Promise.resolve({ status: 200, url: a.url, text: '<html><head><title>x</title></head></html>' });
        if (m === 'audio.play') return window.__bridge.play === 'ok' ? Promise.resolve(true) : Promise.reject(new Error('no route'));
        return Promise.resolve(true);
      };
      window.native = { caps: ['audio'], call: answer, on() {} };
    });
    await page.waitForFunction(() => typeof S !== 'undefined' && S.ready);
    const r = await page.evaluate(async () => {
      const wait = ms => new Promise(r => setTimeout(r, ms));
      const never = await native.call('never', {}, { timeout: 150 }).then(() => 'answered', e => e.name);
      let open = 'pending'; native.call('never', {}, { timeout: 0 }).then(() => (open = 'answered'), () => (open = 'rejected'));
      // the icon pump with timeouts shortened (the real ones are 15 s for the page fetch and 20 s for icon.save)
      const real = native.call;
      native.call = (n, a, o = {}) => real(n, a, { timeout: o.timeout === 0 ? 0 : 200 });
      iconWant.set('hung.example', { siteUrl: 'https://hung.example' }); iconPump();
      const busy1 = iconBusy;
      await wait(800);
      const busy2 = iconBusy, saves = window.__bridge.calls.filter(m => m === 'icon.save').length;
      native.call = real;

      // Home Assistant: a socket that never opens, then one that signs in and never answers a request
      WS_CONNECT = 200; WS_REPLY = 200;
      haToken = async () => 'tok';
      let mode = 'silent';
      window.WebSocket = class {
        constructor() { if (mode === 'signin') setTimeout(() => this.onmessage?.({ data: JSON.stringify({ type: 'auth_required' }) }), 10); }
        send(x) { const m = JSON.parse(x); if (m.type === 'auth') setTimeout(() => this.onmessage?.({ data: JSON.stringify({ type: 'auth_ok' }) }), 10); }
        close() { if (!this.closed) { this.closed = true; setTimeout(() => this.onclose?.(), 1000); } } // a slow close
      };
      const tc = Date.now();
      const connect = await haCall({ type: 'auth/current_user' }).then(() => 'answered', e => e.message);
      const connectMs = Date.now() - tc;
      mode = 'signin';
      const tr = Date.now();
      const reply = await haCall({ type: 'auth/current_user' }).then(() => 'answered', e => e.message);
      const replyMs = Date.now() - tr, freed = wsP === null;
      // sync() as a whole: AC.busy clears, and a sync asked for meanwhile joins the same run
      AC.auth = { x: 1 }; AC.welcome = null; AC.user = null;
      const s1 = sync(), busy = AC.busy, s2 = sync(), same = AC.busy === busy, busyDuring = !!AC.busy;
      await s1; await s2;
      const busyAfter = AC.busy, err = AC.err;
      AC.auth = null; AC.again = false;
      return { never, open, busy1, busy2, saves, connect, connectMs, reply, replyMs, freed, same, busyDuring, busyAfter, err };
    });
    check('native.call: a call the app never answers rejects after its timeout', r.never === 'TimeoutError', r.never);
    check('native.call: timeout 0 waits (sign-in sheet)', r.open === 'pending');
    check('a hung icon.save frees its iconBusy slot', r.busy1 === 1 && r.busy2 === 0 && r.saves >= 1, `busy ${r.busy1} → ${r.busy2}, ${r.saves} icon.save call(s)`);
    check('HA: a socket that never connects times out', /didn't answer \(connecting\)/.test(r.connect) && r.connectMs < 1000, `${r.connect} after ${r.connectMs} ms`);
    check('HA: a request never answered times out; the socket is dropped at once', /didn't answer/.test(r.reply) && r.replyMs < 1000 && r.freed, `${r.reply} after ${r.replyMs} ms`);
    check('HA: sync() ends and AC.busy clears', r.same && r.busyDuring && r.busyAfter === null && /didn't answer/.test(r.err), r.err);
    check('no page errors (timeouts)', errors.length === 0, errors.join(' | '));

    // NativeAudio.play(): paused until the app has played
    const a = await page.evaluate(async () => {
      const el = P.el; el._src = 'https://example.com/ep.mp3'; el.paused = true;
      window.__bridge.play = 'fail';
      const e1 = await el.play().then(() => 'played', e => e.message);
      const after1 = el.paused;
      window.__bridge.play = 'ok';
      const p = el.play(); const during = el.paused; await p;
      return { native: el.constructor.name, e1, after1, during, after2: el.paused };
    });
    check('NativeAudio.play(): stays paused when the app fails to play', a.native === 'NativeAudio' && a.e1 === 'no route' && a.after1 === true, JSON.stringify(a));
    check('NativeAudio.play(): unpaused once the app has played', a.during === true && a.after2 === false);

    // dlSkip: capped at 1,000 in memory and in storage
    const d = await page.evaluate(() => {
      for (let i = 0; i < 1005; i++) dlSkipAdd('ep' + i);
      const stored = JSON.parse(localStorage.getItem('feedme.dlskip'));
      return { mem: dlSkip.size, stored: stored.length, first: stored[0], last: stored.at(-1), same: stored.join() === [...dlSkip].join() };
    });
    check('dlSkip: the latest 1,000, in memory and stored alike', d.mem === 1000 && d.stored === 1000 && d.first === 'ep5' && d.last === 'ep1004' && d.same, JSON.stringify(d));
    await ctx.close();
  }

  // 7. the refresh queue, and bad dates
  {
    const { ctx, page, errors } = await open();
    await page.waitForFunction(() => typeof S !== 'undefined' && S.ready);
    const r = await page.evaluate(async () => {
      const wait = ms => new Promise(r => setTimeout(r, ms));
      const mk = id => ({ id, url: `https://example.com/${id}.xml`, title: id, folder: '', error: '', lastFetched: Date.now() - 3600e3 });
      S.feeds = ['a', 'b', 'c', 'd'].map(mk); buildFeedMap();
      const log = [];
      refreshFeed = async f => {
        log.push(f.id);
        await wait(f.id === 'a' ? 400 : 50);
        if (f.id === 'd' && log.filter(x => x === 'd').length === 1) throw new Error('HTTP 500');
        f.error = ''; f.lastFetched = Date.now(); return 0;
      };
      const run1 = refreshAll([S.feedMap.get('a'), S.feedMap.get('b'), S.feedMap.get('d')], { quiet: true });
      await wait(150); // b and d done (d failed), a still going
      // Refresh this feed (c, not in this run), again for b (fetched already), for a (in flight), Try again for d
      let cDone = false;
      const qc = refreshAll([S.feedMap.get('c')], { quiet: true }).then(() => { cDone = log.includes('c'); });
      refreshAll([S.feedMap.get('b')], { quiet: true }); refreshAll([S.feedMap.get('a')], { quiet: true });
      S.view = { type: 'feed', id: 'd' }; S.settings.filter = 'all'; renderList();
      const btn = $('#list [data-act="retry"]');
      btn?.click();
      const disabledDuring = btn?.disabled;
      await run1; await qc;
      await wait(100);
      const btn2 = $('#list [data-act="retry"]');
      const count = id => log.filter(x => x === id).length;
      return { log, cDone, hadBtn: !!btn, disabledDuring, btnNow: btn2 ? btn2.disabled : btn?.disabled, a: count('a'), b: count('b'), c: count('c'), d: count('d'), dErr: S.feedMap.get('d').error };
    });
    check('refresh queue: a feed asked for during a refresh runs after it, and its promise waits for that', r.c === 1 && r.cDone, r.log.join(' '));
    check('refresh queue: one fetched before the ask runs again; one in flight at the ask does not', r.b === 2 && r.a === 1, r.log.join(' '));
    check('refresh queue: Try again during a refresh retries the feed', r.hadBtn && r.d === 2 && r.dErr === '', `${r.d} fetches of d, error '${r.dErr}'`);
    check('Try again: disabled while waiting, not after', r.disabledDuring === true && r.btnNow === false);

    const t = await page.evaluate(() => {
      S.feeds = [{ id: 'f', url: 'https://example.com/f.xml', title: 'F', folder: '', error: '' }]; buildFeedMap();
      S.articles.clear(); invalidateDups();
      S.articles.set('f:bad', { id: 'f:bad', feedId: 'f', title: 'Bad date', link: 'https://example.com/bad', date: 'not a date', read: false, added: Date.now(), lastSeen: Date.now(), html: '', text: '', raw: '' });
      S.view = { type: 'all' }; S.settings.filter = 'all';
      let err = ''; try { renderList(); } catch (e) { err = e.message; }
      const rows = $$('#list .item').length;
      applySync({ feeds: [{ id: 'f', url: 'https://example.com/f.xml', title: 'F' }], gone: {}, stars: {
        'f:s1': { on: 1, a: { feedId: 'f', title: 'Synced', link: 'https://example.com/s1', date: 'garbage' } },
        'f:s2': { on: 1, a: { feedId: 'f', title: 'Synced 2', link: 'https://example.com/s2', date: 1700000000000 } },
      } });
      try { renderList(); } catch (e) { err ||= e.message; }
      return { err, rows, d1: S.articles.get('f:s1')?.date, d2: S.articles.get('f:s2')?.date, rows2: $$('#list .item').length };
    });
    check('a bad article date does not break the list', !t.err && t.rows === 1 && t.rows2 === 3, t.err || `${t.rows} then ${t.rows2} rows`);
    check('applySync: a synced star with a bad date gets a real one', typeof t.d1 === 'number' && t.d1 > 1.7e12 && t.d2 === 1700000000000, `${t.d1} / ${t.d2}`);
    check('no page errors (queue, dates)', errors.length === 0, errors.join(' | '));
    await ctx.close();
  }

  // 9. refresh at scale (#48): an article is written again only when it changed or its lastSeen is a day old; prune
  //    allows lastSeen that day; renders during a refresh are spaced out; one rule for a feed's kind
  {
    const { ctx, page, errors } = await open();
    await page.waitForFunction(() => typeof S !== 'undefined' && S.ready);
    const r = await page.evaluate(async () => {
      const day = 864e5, now = Date.now();
      S.articles.clear(); invalidateDups(); S.dirty.clear();
      const feed = { id: 'w', url: 'https://example.com/w.xml', title: 'W', folder: '', error: '' };
      const pod = { id: 'p', url: 'https://example.com/p.xml', title: 'P', folder: '', error: '' };
      const vid = { id: 'v', url: 'https://example.com/v.xml', title: 'V', folder: '', error: '' };
      S.feeds = [feed, pod, vid]; buildFeedMap();
      const item = (j, o = {}) => ({ guid: 'g' + j, link: 'https://example.com/' + j, title: 'T' + j, date: now - j * 36e5, html: '<p>x' + j + '</p>', ...o });
      mergeItems(feed, [item(1), item(2), item(3)]);
      S.dirty.clear();
      mergeItems(feed, [item(1), item(2), item(3)]);
      const same = S.dirty.size;
      mergeItems(feed, [item(1, { title: 'T1 new' }), item(2), item(3)]);
      const changed = [...S.dirty]; S.dirty.clear();
      const a3 = [...S.articles.values()].find(a => a.title === 'T3');
      a3.lastSeen = now - day - 1000;
      mergeItems(feed, [item(1, { title: 'T1 new' }), item(2), item(3)]);
      const stale = [...S.dirty]; S.dirty.clear();
      // prune: keepDays 7; dated and last seen 7½ days ago is kept (the day's grace), 8½ days ago is not
      S.settings.keepDays = 7;
      const old = (id, seen) => S.articles.set(id, { id, feedId: 'w', title: id, link: 'https://example.com/' + id, date: now - 30 * day, read: true, added: now - 30 * day, lastSeen: now - seen * day, html: '', text: '', raw: '' });
      old('w:graced', 7.5); old('w:gone', 8.5);
      prune();
      const kept = S.articles.has('w:graced'), gone = !S.articles.has('w:gone');
      // kinds: audio episodes → podcast; only video files (mediaVideo) → site, in Manage as everywhere else
      mergeItems(pod, [item(1, { audio: 'https://example.com/1.mp3' })]);
      mergeItems(vid, [item(1, { audio: 'https://example.com/1.mp4', mediaVideo: true })]);
      const kinds = [feed, pod, vid].map(f => [factKind(f), isYtFeed(f), isPodFeed(f), showList().some(s => s.id === f.id)]);
      // renders during a 12-feed refresh with 60 ms fetches: spaced 500 ms apart, not every 3 feeds
      const many = Array.from({ length: 12 }, (_, i) => ({ id: 'm' + i, url: `https://example.com/m${i}.xml`, title: 'M' + i, folder: '', error: '' }));
      S.feeds = many; saveFeeds();
      const realFetch = refreshFeed, realNav = renderNav;
      let navs = 0;
      refreshFeed = async f => { await new Promise(r => setTimeout(r, 60)); f.lastFetched = Date.now(); return 0; };
      renderNav = (...a) => { navs++; return realNav(...a); };
      await refreshAll(S.feeds, { quiet: true });
      refreshFeed = realFetch; renderNav = realNav;
      return { same, changed: changed.length, stale: stale.length, a3: stale[0] === a3.id, kept, gone, kinds, navs };
    });
    check('mergeItems: refetched unchanged articles are not written again', r.same === 0, `${r.same} dirty`);
    check('mergeItems: a changed article is written', r.changed === 1, `${r.changed} dirty`);
    check('mergeItems: an article last seen over a day ago is written (lastSeen moves on)', r.stale === 1 && r.a3, `${r.stale} dirty`);
    check('prune: a day of grace on lastSeen', r.kept && r.gone, JSON.stringify({ kept: r.kept, gone: r.gone }));
    check('feed kinds agree (Manage, isYtFeed/isPodFeed, Shows): site, podcast, video files only = site',
      JSON.stringify(r.kinds) === JSON.stringify([['site', false, false, false], ['podcast', false, true, true], ['site', false, false, false]]), JSON.stringify(r.kinds));
    check('refresh: renders spaced out (12 feeds in ~180 ms: at most 1 during, 1 after)', r.navs >= 1 && r.navs <= 2, `${r.navs} renderNav calls`);
    check('no page errors (refresh at scale)', errors.length === 0, errors.join(' | '));
    await ctx.close();
  }

  // 10. SANITIZE_V (#46): what an older, weaker sanitize() let through and was stored is cleaned on the next start
  //     after a bump, in the background: from raw where it's kept, else the stored html, and the stored full text
  //     (keeping its saved pictures). An article opened before the pass reaches it is cleaned first. Nothing in any
  //     of it runs. Star snapshots from Home Assistant's buckets are cleaned as they're read (applyStars).
  {
    const hook = () => {
      window.__hits = [];
      window.__pwned = n => window.__hits.push(n);
      window.alert = window.confirm = window.prompt = () => window.__hits.push('dialog');
    };
    const { ctx, page, errors } = await open(hook);
    await page.waitForFunction(() => typeof S !== 'undefined' && S.ready);
    // the store as an old build left it: its sanitize() let all of this through
    await page.evaluate(async () => {
      const bad = n => `<p>Story ${n}</p><img src="x" onerror="__pwned(${n})"><a href="javascript:__pwned(${n})">link</a>`
        + `<iframe srcdoc="<script>parent.__pwned(${n})</script>"></iframe><details open ontoggle="__pwned(${n})">d</details>`
        + `<svg onload="__pwned(${n})"></svg><form><button formaction="javascript:__pwned(${n})">b</button></form>`;
      const now = Date.now(), base = { feedId: 'svf', date: now, added: now, lastSeen: now, read: false, starred: false, text: 'x', words: 3 };
      const arts = [
        { ...base, id: 'sv:raw', title: 'Raw kept', link: 'https://site.example/1', raw: bad(1), html: bad(1) },
        { ...base, id: 'sv:star', title: 'Starred, no raw', link: 'https://site.example/2', raw: '', html: bad(2), starred: true, read: true,
          full: bad(3) + '<p><img src="feedme-img://p/0123abcd.jpg" data-src="https://site.example/pic.jpg" alt="kept"></p>'
            + `<p><img src="feedme-img://p/x.jpg&quot; onerror=&quot;__pwned(9)" data-src="javascript:__pwned(9)"></p>`, fullWords: 5, offline: true },
        { ...base, id: 'sv:open', title: 'Opened before the pass', link: 'https://site.example/3', raw: '', html: bad(4) },
        { ...base, id: 'sv:clean', title: 'Clean', link: 'https://site.example/4', raw: '<p>Fine</p>', html: '<p>Fine</p>' },
      ];
      S.feeds = [{ id: 'svf', url: 'https://site.example/feed.xml', title: 'SV', folder: '', error: '', lastFetched: Date.now() }]; saveFeeds();
      DB.write(arts, []);
      await new Promise(r => setTimeout(r, 300));
      localStorage.setItem('feedme.sanitizeV', JSON.stringify(SANITIZE_V - 1)); // stored by the build before the bump
    });
    await page.reload();
    await page.waitForFunction(() => typeof S !== 'undefined' && S.ready);
    // opened at once, before the background pass gets to it
    const early = await page.evaluate(() => {
      const pending = RESAN.todo?.has('sv:open') ?? false;
      selectArticle('sv:open');
      return { pending, after: RESAN.todo?.has('sv:open') ?? false, body: $('#rbody .content')?.innerHTML ?? 'no content', marker: lsGet('feedme.sanitizeV', 0) === SANITIZE_V };
    });
    await page.waitForFunction(() => lsGet('feedme.sanitizeV', 0) === SANITIZE_V && !RESAN.todo, null, { timeout: 20000 });
    const r = await page.evaluate(async () => {
      for (let i = 0; i < 50 && S.dirty.size; i++) await new Promise(r => setTimeout(r, 100)); // written to IndexedDB
      const stored = Object.fromEntries((await DB.all()).filter(a => a.id.startsWith('sv:')).map(a => [a.id, a]));
      const pick = a => a && { html: a.html, full: a.full || '', text: a.text, words: a.words };
      // a star snapshot read from Home Assistant (an older device's, as weakly cleaned)
      applyStars({ 'sv:remote': { on: true, at: Date.now(), a: { feedId: 'svf', title: 'Remote', link: 'https://site.example/5',
        html: '<p>Remote</p><img src=x onerror="__pwned(5)">', full: '<p>Remote full</p><a href="javascript:__pwned(6)">x</a><img src="feedme-img://p/0123abcd.jpg" onerror="__pwned(6)">' } } });
      // and every one shown in the reader, full text too
      for (const id of ['sv:raw', 'sv:star', 'sv:open', 'sv:remote']) {
        const a = S.articles.get(id); if (a.full) a.showFull = true;
        selectArticle(id); await new Promise(r => setTimeout(r, 300));
        $$('#rbody details').forEach(d => { d.open = !d.open; });
        $$('#rbody a').forEach(x => x.dispatchEvent(new MouseEvent('mouseover', { bubbles: true })));
      }
      await new Promise(r => setTimeout(r, 1000));
      return { mem: Object.fromEntries(['sv:raw', 'sv:star', 'sv:open', 'sv:clean', 'sv:remote'].map(id => [id, pick(S.articles.get(id))])),
        stored: Object.fromEntries(Object.entries(stored).map(([k, a]) => [k, pick(a)])), cleaned: RESAN.cleaned, hits: window.__hits.slice() };
    });
    const BAD = /\son[a-z]+\s*=|javascript:|srcdoc|<svg|<form|<button|<script/i;
    const dirty = o => Object.entries(o).filter(([, a]) => a && BAD.test(a.html + a.full)).map(([k]) => k);
    check('SANITIZE_V: an article opened before the pass is cleaned first', early.pending && !early.after && !early.marker && !BAD.test(early.body),
      JSON.stringify({ pending: early.pending, after: early.after, marker: early.marker, body: early.body.slice(0, 300) }));
    check('SANITIZE_V: stored html and full text cleaned after the bump (in memory)', dirty(r.mem).length === 0, dirty(r.mem).join(', '));
    check('SANITIZE_V: …and in IndexedDB', Object.keys(r.stored).length === 4 && dirty(r.stored).length === 0, `${Object.keys(r.stored).length} stored; dirty: ${dirty(r.stored).join(', ')}`);
    check('SANITIZE_V: html cleaned again from raw where kept', r.mem['sv:raw'].html.startsWith('<p>Story 1</p>') && r.mem['sv:raw'].html.includes('<details'), r.mem['sv:raw'].html);
    const star = r.mem['sv:star'];
    check('SANITIZE_V: the saved picture of an offline article is kept (feedme-img, web address in data-src)',
      star.full.includes('<img src="feedme-img://p/0123abcd.jpg" data-src="https://site.example/pic.jpg"') && !/feedme-img:\/\/p\/x\.jpg/.test(star.full), star.full);
    check('SANITIZE_V: an article already clean is left alone; the others counted', r.mem['sv:clean'].html === '<p>Fine</p>' && r.cleaned === 3, `cleaned ${r.cleaned}`);
    check("star snapshots from Home Assistant are cleaned as they're read (applyStars)",
      r.mem['sv:remote'] && !BAD.test(r.mem['sv:remote'].html + r.mem['sv:remote'].full) && !r.mem['sv:remote'].full.includes('feedme-img:'), JSON.stringify(r.mem['sv:remote']));
    check('SANITIZE_V: nothing ran (stored, cleaned, shown in the reader)', r.hits.length === 0, 'ran: ' + r.hits.join(', '));
    // the next start: the version is current, no pass
    await page.reload();
    await page.waitForFunction(() => typeof S !== 'undefined' && S.ready);
    const again = await page.evaluate(async () => { await new Promise(r => setTimeout(r, 2500)); return { todo: RESAN.todo, cleaned: RESAN.cleaned }; });
    check('SANITIZE_V: no pass once the version is current', again.todo === null && again.cleaned === 0, JSON.stringify(again));
    check('no page errors (SANITIZE_V)', errors.length === 0, errors.join(' | '));
    await ctx.close();
  }


  // 11. the app's own paths (#49): a feed read through the app's fetch (window.native caps 'fetch', stubbed here, as
  //     the page in the app has it), and the start-up migrations (feedme.schema): an old store is brought up to date
  //     once, in order, with the old dedup flag honoured
  {
    const { ctx, page, errors } = await open(() => {
      const RSS = '<?xml version="1.0"?><rss version="2.0"><channel><title>App feed</title><link>https://app.example/</link>'
        + '<item><title>One</title><link>https://app.example/1</link><guid>a1</guid><description>&lt;p&gt;Hello&lt;/p&gt;</description></item></channel></rss>';
      window.__fetches = [];
      window.native = { caps: ['fetch'], on() {}, async call(m, a) {
        if (m !== 'fetch') throw new Error('Unknown method ' + m);
        window.__fetches.push(a.url);
        return a.url === 'https://app.example/feed.xml' ? { status: 200, url: a.url, text: RSS } : { status: 404, url: a.url, text: 'Not found' };
      } };
    });
    await page.waitForFunction(() => typeof S !== 'undefined' && S.ready);
    const r = await page.evaluate(async () => {
      const ok = { id: 'app1', url: 'https://app.example/feed.xml', title: 'App feed', folder: '', siteUrl: '', error: '', via: 'https://old-proxy.example/' };
      const bad = { id: 'app2', url: 'https://app.example/missing.xml', title: 'Missing', folder: '', siteUrl: '', error: '' };
      S.feeds = [ok, bad]; saveFeeds();
      await refreshAll(S.feeds, { quiet: true });
      return { app: APP_FETCH, fetches: window.__fetches, err: bad.error, arts: [...S.articles.values()].filter(a => a.feedId === 'app1').map(a => a.title),
        text: await fetchText('https://app.example/feed.xml', t => t.length).catch(e => e.message) };
    });
    check("app fetch: a feed is read through native.call('fetch') (APP_FETCH), an old stored via ignored", r.app && r.arts.join() === 'One' && r.fetches.includes('https://app.example/feed.xml') && r.text > 0, JSON.stringify(r));
    check('app fetch: a missing feed says "HTTP 404"', r.err === 'HTTP 404', r.err);

    // a store from before feedme.schema: a Short, two copies of one story (the old dedup flag set: left alone), a feed
    // from before per-field times
    await page.evaluate(async () => {
      const t = Date.now(), rec = (id, o) => ({ id, feedId: 'm1', title: 'Story', link: 'https://m.example/s', date: t, read: false, starred: false, added: t, lastSeen: t, html: '<p>x</p>', text: 'x', raw: '', ...o });
      S.feeds = []; saveFeeds(); S.articles.clear();
      localStorage.setItem('feedme.feeds', JSON.stringify([{ id: 'm1', url: 'https://m.example/feed.xml', title: 'Old feed', folder: 'F', siteUrl: '', error: '', at: 5000, lastFetched: Date.now() }]));
      DB.write([rec('m1:short', { title: 'Short', link: 'https://www.youtube.com/shorts/abcdefghijk', video: 'abcdefghijk' }), rec('m1:a'), rec('m1:b', { added: t + 1 })], []);
      await new Promise(r => setTimeout(r, 300));
      localStorage.removeItem('feedme.schema'); localStorage.setItem('feedme.dedup', '1');
    });
    await page.reload();
    await page.waitForFunction(() => typeof S !== 'undefined' && S.ready);
    const m = await page.evaluate(async () => {
      await new Promise(r => setTimeout(r, 300));
      const f = S.feeds.find(x => x.id === 'm1');
      return { schema: lsGet('feedme.schema', 0), n: MIGRATIONS.length, dedupFlag: localStorage.getItem('feedme.dedup'), ids: [...S.articles.keys()].filter(id => id.startsWith('m1:')).sort().join(),
        stored: (await DB.all()).map(a => a.id).filter(id => id.startsWith('m1:')).sort().join(), times: f && [f.fat, f.pat, f.prat, JSON.stringify(f.ft)] };
    });
    check('migrations: all run once, feedme.schema is their count, the old dedup flag is gone', m.schema === m.n && m.n >= 3 && m.dedupFlag === null, JSON.stringify(m));
    check('migration 1: a stored Short is removed (memory and IndexedDB)', !m.ids.includes('m1:short') && !m.stored.includes('m1:short'), m.ids + ' | ' + m.stored);
    check('migration 2: with the old dedup flag set, the dedup pass isn\'t run again', m.ids === 'm1:a,m1:b', m.ids);
    check('migration 3: a feed from before per-field times dates them from its at', JSON.stringify(m.times) === JSON.stringify([5000, 5000, 0, '{"title":5000,"url":5000,"siteUrl":5000}']), JSON.stringify(m.times));
    check('no page errors (app paths, migrations)', errors.length === 0, errors.join(' | '));
    await ctx.close();
  }
  await browser.close();
} catch (e) { console.error(e); failed++; }
finally { server.kill(); }
console.log(failed ? `${failed} check(s) failed` : 'all checks passed');
process.exit(failed ? 1 : 0);

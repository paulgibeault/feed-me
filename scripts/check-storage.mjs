#!/usr/bin/env node
// Checks that storage failures don't wedge the page (issue #41), in WebKit (390x844 mobile viewport):
//  - a QuotaExceededError from localStorage (saveFeeds) or any other throw inside a refresh still ends it: the next
//    refresh runs and the spinner stops
//  - a failed startup shows the error screen with a Reload button, not a blank page
//  - an aborted IndexedDB write keeps its articles dirty, and the next flush (on its own, after a backoff) writes them
//  - IndexedDB failing to open says so once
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

  await browser.close();
} catch (e) { console.error(e); failed++; }
finally { server.kill(); }
console.log(failed ? `${failed} check(s) failed` : 'all checks passed');
process.exit(failed ? 1 : 0);

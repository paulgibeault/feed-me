#!/usr/bin/env node
// Refresh benchmark (issue #48), in Playwright WebKit. Not part of the release gate: it measures, it doesn't pass or fail.
// It loads index.html, subscribes to synthetic feeds (a tenth YouTube channels, a tenth podcasts, the rest sites) whose
// fetches are answered in the page after a short fake network delay, refreshes once to fill the store, then measures:
//   - a steady refresh (every feed lists the same items again): IndexedDB records written, renders, timings
//   - a refresh a day later (every article's lastSeen moved back 25 hours): the records that must be written then
//   - single calls at that size: counts(), renderNav, renderList, renderManage, suggestedPairs
//
//   NODE_PATH=<a node_modules with playwright> node scripts/bench-refresh.mjs [--feeds 100] [--per 20] [--delay 40] [--port 8221]
//
// --per is articles per feed (the issue's 500 feeds × 20,000 articles is --feeds 500 --per 40). Prints one JSON line
// at the end as well as the table.
import { spawn } from 'node:child_process';
import { fileURLToPath } from 'node:url';
import { dirname, resolve } from 'node:path';
import { webkit } from './playwright.mjs';

const arg = (k, d) => { const i = process.argv.indexOf('--' + k); return i > 0 ? +process.argv[i + 1] : d; };
const FEEDS = arg('feeds', 100), PER = arg('per', 20), DELAY = arg('delay', 40), PORT = arg('port', 8221);
const root = resolve(dirname(fileURLToPath(import.meta.url)), '..');
const server = spawn('python3', [resolve(root, 'ios/scripts/range_serve.py'), root, String(PORT)], { stdio: 'ignore' });

try {
  await new Promise(r => setTimeout(r, 700));
  const browser = await webkit.launch();
  const page = await (await browser.newContext({ viewport: { width: 1280, height: 900 } })).newPage();
  const errors = []; page.on('pageerror', e => errors.push(e.message));
  await page.goto(`http://127.0.0.1:${PORT}/index.html`);
  await page.waitForFunction(() => typeof S !== 'undefined' && S.ready);
  // the first-launch topics sheet, if it is up, stays out of the way
  await page.evaluate(() => { for (const d of document.querySelectorAll('dialog[open]')) d.close(); });

  const r = await page.evaluate(async ({ FEEDS, PER, DELAY }) => {
    const now = Date.now(), ms = () => performance.now();
    const lorem = 'Lorem ipsum dolor sit amet, consectetur adipiscing elit, sed do eiusmod tempor incididunt ut labore et dolore magna aliqua. ';
    // feed i: kind by i % 10 (0 YouTube, 1 podcast, else site); the same items on every fetch
    const feeds = [], items = new Map();
    for (let i = 0; i < FEEDS; i++) {
      const kind = i % 10 === 0 ? 'yt' : i % 10 === 1 ? 'pod' : 'site';
      const url = kind === 'yt' ? `https://www.youtube.com/feeds/videos.xml?channel_id=UCbench${i}` : `https://bench${i}.example.com/feed.xml`;
      const f = { id: 'bench' + i, url, title: `Bench feed ${i}`, siteUrl: `https://bench${i}.example.com/`, folder: i % 4 ? '' : 'Folder ' + (i % 3), error: '' };
      feeds.push(f);
      items.set(url, Array.from({ length: PER }, (_, j) => {
        const link = `https://bench${i}.example.com/story/${j}`;
        return { guid: link, link, title: `Feed ${i} story ${j}`, date: now - (j + 1) * 36e5 * 6 * (20 / PER), author: '',
          html: `<p>${lorem.repeat(8)}</p><p>Story ${j} of feed ${i}. ${lorem.repeat(4)}</p>`,
          ...(kind === 'yt' ? { video: 'vid' + String(i * 1000 + j).padStart(8, '0'), image: `https://i.ytimg.com/vi/x${i}_${j}/hq.jpg` } : {}),
          ...(kind === 'pod' ? { audio: `https://bench${i}.example.com/ep${j}.mp3`, dur: 1800, image: `https://bench${i}.example.com/art.jpg` } : {}) };
      }));
    }
    // fetches answered here, after DELAY ms: the same parsed result every time
    fetchVia = async url => { await new Promise(r => setTimeout(r, DELAY)); return { via: 'direct', result: { title: '', link: '', items: items.get(url).map(x => ({ ...x })) } }; };
    toast = () => {};
    // counters
    const C = { puts: 0, bytes: 0, writes: 0, nav: 0, list: 0, navMs: 0, listMs: 0, counts: 0, countsMs: 0 };
    const w = DB.write.bind(DB);
    DB.write = (puts, dels) => { if (puts.length || dels.length) C.writes++; C.puts += puts.length; for (const a of puts) C.bytes += JSON.stringify(a).length; return w(puts, dels); };
    const wrap = (name, n, t) => { const f = window[name]; window[name] = function (...a) { const s = ms(); try { return f.apply(this, a); } finally { C[n]++; C[t] += ms() - s; } }; };
    wrap('renderNav', 'nav', 'navMs'); wrap('renderList', 'list', 'listMs'); wrap('counts', 'counts', 'countsMs');
    const reset = () => { for (const k in C) C[k] = 0; };
    const settle = async () => { await new Promise(r => setTimeout(r, 600)); await flush(); await new Promise(r => setTimeout(r, 100)); };
    const refresh = async () => {
      reset();
      // main-thread busy time: how late a 0 ms timer runs, summed, while the refresh goes
      let late = 0, ticking = true, last = ms();
      const tick = () => { const t = ms(); late += Math.max(0, t - last - 4); last = t; if (ticking) setTimeout(tick, 0); };
      setTimeout(tick, 0);
      const t0 = ms(); await refreshAll(S.feeds, { quiet: true }); const wall = ms() - t0;
      ticking = false;
      await settle();
      return { wall: Math.round(wall), busy: Math.round(late), renders: Math.max(C.nav, C.list), nav: C.nav, list: C.list,
        renderMs: Math.round(C.navMs + C.listMs), countsCalls: C.counts, countsMs: Math.round(C.countsMs),
        idbPuts: C.puts, idbMB: +(C.bytes / 1e6).toFixed(1), idbTx: C.writes };
    };

    S.articles.clear(); invalidateDups(); await DB.clear?.();
    S.settings.keepDays = 30; S.view = { type: 'all' };
    S.feeds = feeds; saveFeeds();
    const first = await refresh();
    const steady = await refresh();
    for (const a of S.articles.values()) a.lastSeen = (a.lastSeen || now) - 25 * 36e5; // a day later
    const dayLater = await refresh();
    const steady2 = await refresh();
    // single calls at this size
    const time = (f, n = 5) => { const ts = []; for (let i = 0; i < n; i++) { const s = ms(); f(); ts.push(ms() - s); } ts.sort((a, b) => a - b); return +ts[n >> 1].toFixed(1); };
    const single = { counts: time(() => counts()), renderNav: time(() => renderNav()), renderList: time(() => renderList()) };
    single.renderManage = time(() => renderManage());
    single.suggestedPairs = time(() => suggestedPairs());
    return { feeds: FEEDS, articles: S.articles.size, first, steady, dayLater, steady2, single };
  }, { FEEDS, PER, DELAY });
  await browser.close();

  const row = (k, x) => console.log(`${k.padEnd(10)} wall ${String(x.wall).padStart(6)} ms  busy ${String(x.busy).padStart(6)} ms  renders ${String(x.renders).padStart(4)}  render ${String(x.renderMs).padStart(6)} ms  counts() ×${String(x.countsCalls).padStart(4)} ${String(x.countsMs).padStart(5)} ms  IDB puts ${String(x.idbPuts).padStart(6)} (${x.idbMB} MB, ${x.idbTx} tx)`);
  console.log(`${r.feeds} feeds, ${r.articles} articles, ${DELAY} ms fake fetch delay`);
  row('first', r.first); row('steady', r.steady); row('day later', r.dayLater); row('steady', r.steady2);
  console.log('single calls (median of 5, ms):', Object.entries(r.single).map(([k, v]) => `${k} ${v}`).join(', '));
  if (errors.length) console.log('page errors:', errors.slice(0, 5));
  console.log(JSON.stringify(r));
} finally {
  server.kill();
}

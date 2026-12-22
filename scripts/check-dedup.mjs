#!/usr/bin/env node
// Checks duplicate-article handling (itemKey / mergeItems / dedupeStored / dropCrossDups / syncDupRead in index.html)
// in WebKit, against BBC feeds captured twice (scripts/fixtures/bbc/): BBC's guids carry a counter fragment that moves
// between fetches (…/articles/cq1jjlkn8254o#0, later #1), which made every republish a new article.
//
//   NODE_PATH=<a node_modules with playwright> node scripts/check-dedup.mjs
//
// Exits non-zero if a check fails.
import { createRequire } from 'node:module';
import { readFileSync, readdirSync } from 'node:fs';
import { spawn } from 'node:child_process';
import { fileURLToPath } from 'node:url';
import { dirname, join, resolve } from 'node:path';

const require = createRequire(import.meta.url);
const { webkit } = require('playwright');
const here = dirname(fileURLToPath(import.meta.url)), root = resolve(here, '..');
const fx = join(here, 'fixtures', 'bbc');
const snap = (n, f) => readFileSync(join(fx, n, f), 'utf8');
const snaps = readdirSync(fx).filter(d => /^s\d+$/.test(d)).sort();
const [A, B] = [snaps[0], snaps[snaps.length - 1]];
// a copy of the first capture with every counter moved on (what a later refresh can look like)
const bump = x => x.replace(/(<guid[^>]*>[^<#]*#)(\d+)(<\/guid>)/g, (_, a, n, b) => a + (+n + 1) + b);

const PORT = 8281 + Math.floor(Math.random() * 9);
const server = spawn('python3', [join(root, 'ios/scripts/range_serve.py'), root, String(PORT)], { stdio: 'ignore' });
let failed = 0;
const check = (name, ok, extra = '') => { console.log(`${ok ? 'ok  ' : 'FAIL'} ${name}${extra ? ' — ' + extra : ''}`); if (!ok) failed++; };

try {
  await new Promise(r => setTimeout(r, 700));
  const browser = await webkit.launch();
  const page = await browser.newPage();
  const errors = []; page.on('pageerror', e => errors.push(e.message));
  const url = `http://127.0.0.1:${PORT}/index.html`;
  await page.goto(url);
  await page.waitForFunction(() => typeof S !== 'undefined' && S.ready);

  const T = { top1: snap(A, 'top.xml'), top2: snap(B, 'top.xml'), uk1: snap(A, 'uk.xml'), uk2: snap(B, 'uk.xml') };
  T.topBump = bump(T.top1);
  const guidsOf = x => [...x.matchAll(/<guid[^>]*>([^<]*)<\/guid>/g)].map(m => m[1]);
  const moved = guidsOf(T.top1).filter(g => !guidsOf(T.top2).includes(g) && guidsOf(T.top2).some(h => h.split('#')[0] === g.split('#')[0]));
  console.log(`captures ${A} and ${B}: ${moved.length} Top stories guids changed only their #counter, e.g. ${moved.slice(0, 2).map(g => g + ' → ' + guidsOf(T.top2).find(h => h.split('#')[0] === g.split('#')[0])).join(', ')}`);

  // 1. two captures (and a bumped copy) through parse + merge: no duplicates
  const r1 = await page.evaluate(T => {
    S.articles.clear(); S.settings.keepDays = 3650;
    const feed = { id: 'top', url: 'https://feeds.bbci.co.uk/news/rss.xml', title: 'BBC News', siteUrl: 'https://www.bbc.co.uk/news', folder: '', error: '' };
    S.feeds = [feed]; buildFeedMap();
    const n1 = mergeItems(feed, parseFeed(T.top1, feed.url).items);
    const n2 = mergeItems(feed, parseFeed(T.top2, feed.url).items);
    const n3 = mergeItems(feed, parseFeed(T.topBump, feed.url).items);
    const arts = [...S.articles.values()], links = arts.map(a => canonUrl(a.link));
    // what the old key (the raw guid) would have made of the same three fetches
    const oldIds = new Set([T.top1, T.top2, T.topBump].flatMap(x => parseFeed(x, feed.url).items.map(i => i.guid || i.link)));
    return { n1, n2, n3, count: arts.length, uniq: new Set(links).size, oldCount: oldIds.size };
  }, T);
  check('Top stories: two real captures + a bumped copy make no duplicates', r1.count === r1.uniq && r1.n3 === 0,
    `${r1.n1} then +${r1.n2} then +${r1.n3}: ${r1.count} articles, ${r1.uniq} stories (the raw-guid key gave ${r1.oldCount})`);

  // 2. existing articles (old ids, no key yet) are found by address: same id, read/starred/position kept, nothing new
  const r2 = await page.evaluate(T => {
    S.articles.clear();
    const feed = S.feedMap.get('top'), items = parseFeed(T.top1, feed.url).items;
    items.forEach((it, i) => { // stored by the old code: id = hash of the raw guid (with its #counter)
      const id = feed.id + ':' + hash(it.guid);
      S.articles.set(id, { id, feedId: feed.id, title: it.title, link: it.link, date: it.date, read: i % 2 === 0, starred: i === 1, pos: i === 2 ? 42 : 0, added: 1, lastSeen: 1, html: '', text: '', raw: '' });
    });
    const before = new Map([...S.articles.values()].map(a => [a.id, { read: a.read, starred: a.starred, pos: a.pos }]));
    const n = mergeItems(feed, parseFeed(T.topBump, feed.url).items) + mergeItems(feed, parseFeed(T.top2, feed.url).items);
    const sameIds = [...before.keys()].every(id => S.articles.has(id));
    const kept = [...before].every(([id, s]) => { const a = S.articles.get(id); return a.read === s.read && a.starred === s.starred && a.pos === s.pos; });
    const fresh = parseFeed(T.top2, feed.url).items.filter(it => !items.some(o => canonUrl(o.link) === canonUrl(it.link))).length;
    return { n, fresh, sameIds, kept, keyed: [...before.keys()].filter(id => S.articles.get(id).k).length, total: before.size };
  }, T);
  check('migration: stored articles keep their ids and state; only new stories are added', r2.sameIds && r2.kept && r2.n === r2.fresh,
    `${r2.n} added (${r2.fresh} new stories in the later capture), ${r2.keyed}/${r2.total} stored articles now keyed`);

  // 2b. one story in two sections of one fetch (#1 and #9): one article, fresh or stored before keys
  const r2b = await page.evaluate(T => {
    S.articles.clear();
    const feed = S.feedMap.get('top'), items = parseFeed(T.top1, feed.url).items;
    const twice = x => [...x, { ...x[0], guid: x[0].guid.replace(/#\d+$/, '#9') }];
    const fresh = mergeItems(feed, twice(items));
    S.articles.clear();
    const it = items[0], id = feed.id + ':' + hash(it.guid);
    S.articles.set(id, { id, feedId: feed.id, title: it.title, link: it.link, date: it.date, read: true, starred: false, added: 1, lastSeen: 1, html: '', text: '', raw: '' });
    const legacy = mergeItems(feed, twice(parseFeed(T.topBump, feed.url).items));
    const copies = [...S.articles.values()].filter(a => canonUrl(a.link) === canonUrl(it.link));
    return { fresh, n: items.length, legacy, copies: copies.length, read: copies[0]?.read, sameId: copies[0]?.id === id };
  }, T);
  check('one story listed twice in a fetch is one article', r2b.fresh === r2b.n && r2b.copies === 1 && r2b.sameId && r2b.read === true && r2b.legacy === r2b.n - 1,
    `fresh: ${r2b.fresh} for ${r2b.n} stories; over a stored copy: +${r2b.legacy}, ${r2b.copies} copy, read kept`);

  // 3. cross-feed: Top stories + UK show each story once; reading one reads the other; a later copy arrives read
  const r3 = await page.evaluate(T => {
    S.articles.clear();
    const top = { id: 'top', url: 'https://feeds.bbci.co.uk/news/rss.xml', title: 'BBC News', siteUrl: 'https://www.bbc.co.uk/news', folder: '', error: '' };
    const uk = { id: 'uk', url: 'https://feeds.bbci.co.uk/news/uk/rss.xml', title: 'BBC UK', siteUrl: 'https://www.bbc.co.uk/news/uk', folder: '', error: '' };
    S.feeds = [top, uk]; buildFeedMap();
    mergeItems(top, parseFeed(T.top1, top.url).items);
    const ukItems = parseFeed(T.uk1, uk.url).items, late = ukItems.pop(); // one UK story held back
    mergeItems(uk, ukItems);
    S.view = { type: 'all' }; S.settings.filter = 'all'; S.query = '';
    const all = visibleArticles(), links = all.map(a => canonUrl(a.link)), unreadAll = counts().total;
    const shared = [...S.articles.values()].filter(a => a.feedId === 'uk' && [...S.articles.values()].some(o => o.feedId === 'top' && canonUrl(o.link) === canonUrl(a.link)));
    S.view = { type: 'feed', id: 'uk' };
    const ukView = visibleArticles().length;
    S.view = { type: 'all' };
    // read the UK copy the way the app does (toggle / open / mark read all call syncPairedState)
    const u = shared[0], t = [...S.articles.values()].find(o => o.feedId === 'top' && canonUrl(o.link) === canonUrl(u.link));
    u.read = true; syncPairedState(u, { read: true });
    const otherRead = t.read;
    // the held-back story: read in Top stories first, then it reaches UK
    const tl = [...S.articles.values()].find(o => o.feedId === 'top' && canonUrl(o.link) === canonUrl(late.link));
    if (tl) { tl.read = true; syncPairedState(tl, { read: true }); }
    mergeItems(uk, [late]);
    const lateCopy = [...S.articles.values()].find(o => o.feedId === 'uk' && canonUrl(o.link) === canonUrl(late.link));
    return { unreadAll, shown: all.length, uniq: new Set(links).size, total: S.articles.size - 1, shared: shared.length, ukView, ukCount: ukItems.length, otherRead, lateShared: !!tl, lateRead: lateCopy?.read };
  }, T);
  check('cross-feed: All shows each story once', r3.shown === r3.uniq && r3.shared > 0, `${r3.shown} rows for ${r3.total} articles (${r3.shared} stories in both feeds)`);
  check('cross-feed: the All unread count counts each story once', r3.unreadAll === r3.shown, `${r3.unreadAll} unread`);
  check('cross-feed: the UK feed view still lists all of its own', r3.ukView === r3.ukCount, `${r3.ukView}/${r3.ukCount}`);
  check('cross-feed: reading one copy reads the other', r3.otherRead === true);
  check('cross-feed: a copy arriving after the story was read comes in read', !r3.lateShared || r3.lateRead === true, r3.lateShared ? '' : '(held-back story is not in Top stories: skipped)');

  // 4. the query string as identity, tracking stripped, numeric fragments on one page in one fetch
  const r4 = await page.evaluate(() => {
    S.articles.clear();
    const wp = { id: 'wp', url: 'https://blog.example.org/feed/', title: 'Blog', siteUrl: 'https://blog.example.org/', folder: '', error: '' };
    const log = { id: 'log', url: 'https://example.com/changes.xml', title: 'Changes', siteUrl: 'https://example.com/', folder: '', error: '' };
    S.feeds = [wp, log]; buildFeedMap();
    const post = (p, src) => ({ guid: `https://blog.example.org/?p=${p}`, link: `https://blog.example.org/?p=${p}&utm_source=${src}&utm_medium=rss`, title: 'Post ' + p, date: Date.now() - p * 1000, html: '<p>x</p>' });
    const a = mergeItems(wp, [post(123, 'rss'), post(124, 'rss')]);
    const b = mergeItems(wp, [post(123, 'feedly'), post(124, 'inoreader'), post(125, 'rss')]);
    // guids without a guid: the link (with varying tracking) is the key
    const noGuid = (p, src) => ({ guid: '', link: `https://blog.example.org/archives?id=${p}&utm_campaign=${src}`, title: 'Arch ' + p, date: Date.now(), html: '' });
    const c = mergeItems(wp, [noGuid(7, 'a'), noGuid(8, 'a')]) + mergeItems(wp, [noGuid(7, 'b'), noGuid(8, 'c')]);
    const entry = n => ({ guid: `https://example.com/changes#${n}`, link: 'https://example.com/changes', title: 'Release ' + n, date: Date.now() - n * 864e5, html: '' });
    const d = mergeItems(log, [entry(1), entry(2), entry(3)]) + mergeItems(log, [entry(1), entry(2), entry(3)]);
    S.view = { type: 'all' }; S.settings.filter = 'all'; S.query = '';
    const logAll = visibleArticles().filter(x => x.feedId === 'log').length;
    const logUnread = counts().total - [...S.articles.values()].filter(x => x.feedId === 'wp' && !x.read).length;
    const r1 = [...S.articles.values()].find(x => x.feedId === 'log' && x.title === 'Release 1');
    r1.read = true; syncPairedState(r1, { read: true });
    const r2Read = [...S.articles.values()].find(x => x.feedId === 'log' && x.title === 'Release 2').read;
    mergeItems(log, [entry(4)]);
    const r4Read = [...S.articles.values()].find(x => x.feedId === 'log' && x.title === 'Release 4').read;
    return { a, b, c, d, logAll, logUnread, r2Read, r4Read, wp: [...S.articles.values()].filter(x => x.feedId === 'wp').length, strip: stripTracking('https://x.org/a?id=5&utm_source=rss&at_medium=RSS#top'), keep: stripTracking('https://x.org/a?b=1%202&c=3') };
  });
  check('?p=123 / ?p=124 stay two articles; tracking changes add nothing', r4.a === 2 && r4.b === 1, `+${r4.a}, then +${r4.b} (only ?p=125)`);
  check('link-keyed items (?id=) ignore tracking parameters', r4.c === 2 && r4.wp === 5, `+${r4.c}, ${r4.wp} in the feed`);
  check('one page with #1 #2 #3 entries in one fetch stays three independent rows', r4.d === 3 && r4.logAll === 3 && r4.logUnread === 3 && r4.r2Read === false && r4.r4Read === false, `+${r4.d}, all=${r4.logAll}, unread=${r4.logUnread}, r2Read=${r4.r2Read}, r4Read=${r4.r4Read}`);
  check('stripTracking keeps identity parameters and encoding', r4.strip === 'https://x.org/a?id=5#top' && r4.keep === 'https://x.org/a?b=1%202&c=3', `${r4.strip} | ${r4.keep}`);

  // 5. the one-time cleanup at load: seeded duplicates collapse, state carries over, cross-feed copies share read
  await page.evaluate(async T => {
    const top = { id: 'top', url: 'https://feeds.bbci.co.uk/news/rss.xml', title: 'BBC News', siteUrl: 'https://www.bbc.co.uk/news', folder: '', error: '', lastFetched: Date.now() };
    const uk = { id: 'uk', url: 'https://feeds.bbci.co.uk/news/uk/rss.xml', title: 'BBC UK', siteUrl: 'https://www.bbc.co.uk/news/uk', folder: '', error: '', lastFetched: Date.now() };
    localStorage.setItem('feedme.feeds', JSON.stringify([top, uk])); localStorage.setItem('feedme.picked', '1');
    localStorage.removeItem('feedme.dedup');
    const L = 'https://www.bbc.co.uk/news/articles/cq1jjlkn8254o?at_medium=RSS&at_campaign=rss', t0 = Date.UTC(2026, 11, 21, 12);
    const rec = (id, feedId, o) => ({ id, feedId, title: 'Story', link: L, date: t0, read: false, starred: false, added: t0, lastSeen: t0, html: '<p>x</p>', text: 'x', raw: '', ...o });
    const recs = [
      rec('top:old', 'top', { added: t0 }),                                         // the oldest
      rec('top:#1', 'top', { added: t0 + 6e5, read: true }),                         // read in a later batch
      rec('top:#2', 'top', { added: t0 + 12e5, full: '<p>full</p>', fullWords: 900, offline: true, pos: 0 }),
      rec('uk:a', 'uk', { added: t0 + 1 }),                                         // other feed: stays, becomes read
      rec('top:s1', 'top', { link: 'https://www.bbc.co.uk/news/articles/cxyz?at_medium=RSS', title: 'Starred', added: t0 + 5 }),
      rec('top:s2', 'top', { link: 'https://www.bbc.com/news/articles/cxyz', title: 'Starred', added: t0 + 9, starred: true }),
      rec('top:p1', 'top', { link: 'https://www.bbc.co.uk/news/articles/cpos', title: 'Pos', added: t0, pos: 0 }),
      rec('top:p2', 'top', { link: 'https://www.bbc.co.uk/news/articles/cpos#3', title: 'Pos', added: t0 + 7, pos: 120 }),
      rec('top:solo', 'top', { link: 'https://www.bbc.co.uk/news/articles/csolo', title: 'Solo' }),
      rec('log:c1', 'top', { link: 'https://example.com/changes', title: 'Release 1', date: t0, read: true }),
      rec('log:c2', 'top', { link: 'https://example.com/changes', title: 'Release 2', date: t0 + 3 * 864e5, read: false }),
    ];
    await new Promise(res => { const tx = DB.db.transaction('articles', 'readwrite'), st = tx.objectStore('articles'); st.clear(); recs.forEach(r => st.put(r)); tx.oncomplete = res; });
  }, T);
  await page.reload();
  await page.waitForFunction(() => typeof S !== 'undefined' && S.ready);
  await page.waitForTimeout(300);
  const r5 = await page.evaluate(async () => {
    const stored = await DB.all(), g = id => S.articles.get(id);
    return { ids: [...S.articles.keys()].sort(), storedIds: stored.map(a => a.id).sort(), keep: g('top:old'), uk: g('uk:a'), s: g('top:s2'), s1: !!g('top:s1'), p: g('top:p1'), c2: g('log:c2'), flag: localStorage.getItem('feedme.dedup') };
  });
  check('cleanup: same-feed copies collapse to the oldest', r5.ids.join() === 'log:c1,log:c2,top:old,top:p1,top:s2,top:solo,uk:a' && r5.storedIds.join() === r5.ids.join(), r5.ids.join(' '));
  check('cleanup: separate entries on one page (different title and day) stay independent', !!r5.c2 && r5.c2.read === false);
  check('cleanup: read and full text carry over', r5.keep.read === true && r5.keep.full === '<p>full</p>' && r5.keep.fullWords === 900 && r5.keep.offline === true);
  check('cleanup: the starred copy is the one kept (bbc.com = bbc.co.uk, tracking ignored)', r5.s?.starred === true && !r5.s1);
  check('cleanup: listening position carries over', r5.p?.pos === 120);
  check('cleanup: the copy in another feed stays, and is read', r5.uk?.read === true);
  check('cleanup: runs once (versioned flag)', r5.flag === '1');
  await page.evaluate(() => { S.view = { type: 'all' }; S.settings.filter = 'all'; });
  const r6 = await page.evaluate(() => visibleArticles().map(a => a.id));
  check('list after cleanup: the story in two feeds is one row', r6.filter(id => id === 'top:old' || id === 'uk:a').length === 1, r6.join(' '));

  check('no page errors', errors.length === 0, errors.join(' | '));
  await browser.close();
} catch (e) { console.error(e); failed++; }
finally { server.kill(); }
console.log(failed ? `${failed} check(s) failed` : 'all checks passed');
process.exit(failed ? 1 : 0);

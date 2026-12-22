#!/usr/bin/env node
// Checks duplicate-article handling (itemKey / canonUrl / mergeItems / dedupeStored / dropCrossDups / syncDupRead)
// in WebKit (390x844 mobile viewport), against real BBC feeds captured twice (scripts/fixtures/bbc/): BBC's guids
// carry a page-section counter that changes between fetches (…/articles/c804wxv7nl65o#1 → #2, #1 → #5) and even
// appears twice in one fetch (#1 and #9), which made every shift or republish a new article.
//
//   npm run check:dedup        (after `npm install` at the repo root; or NODE_PATH=<a node_modules with playwright> node scripts/check-dedup.mjs)
//
// Exits non-zero if a check fails.
import { readFileSync, readdirSync } from 'node:fs';
import { spawn } from 'node:child_process';
import { fileURLToPath } from 'node:url';
import { dirname, join, resolve } from 'node:path';

import { webkit } from './playwright.mjs';
const here = dirname(fileURLToPath(import.meta.url)), root = resolve(here, '..');
const fx = join(here, 'fixtures', 'bbc');
const snap = (n, f) => readFileSync(join(fx, n, f), 'utf8');
const snaps = readdirSync(fx).filter(d => /^s\d+$/.test(d)).sort();
const [A, B] = [snaps[0], snaps[snaps.length - 1]];
// a copy of the first capture with every counter moved on (what a later refresh can look like)
const bump = x => x.replace(/(<guid[^>]*>[^<#]*#)(\d+)(<\/guid>)/g, (_, a, n, b) => a + (+n + 1) + b);

const PORT = 8161 + Math.floor(Math.random() * 29);
const server = spawn('python3', [join(root, 'ios/scripts/range_serve.py'), root, String(PORT)], { stdio: 'ignore' });
let failed = 0;
const check = (name, ok, extra = '') => { console.log(`${ok ? 'ok  ' : 'FAIL'} ${name}${extra ? ' — ' + extra : ''}`); if (!ok) failed++; };

try {
  await new Promise(r => setTimeout(r, 700));
  const browser = await webkit.launch();
  const ctx = await browser.newContext({ viewport: { width: 390, height: 844 }, isMobile: true, hasTouch: true, deviceScaleFactor: 3 });
  const page = await ctx.newPage();
  const errors = []; page.on('pageerror', e => errors.push(e.message));
  const url = `http://127.0.0.1:${PORT}/index.html`;
  await page.goto(url);
  await page.waitForFunction(() => typeof S !== 'undefined' && S.ready);

  const T = { top1: snap(A, 'top.xml'), top2: snap(B, 'top.xml'), uk1: snap(A, 'uk.xml'), uk2: snap(B, 'uk.xml') };
  T.topBump = bump(T.top1);
  const guidsOf = x => [...x.matchAll(/<guid[^>]*>([^<]*)<\/guid>/g)].map(m => m[1]);
  const moved = guidsOf(T.top1).filter(g => !guidsOf(T.top2).includes(g) && guidsOf(T.top2).some(h => h.split('#')[0] === g.split('#')[0]));
  console.log(`captures ${A} and ${B}: ${moved.length} Top stories guids changed only their #counter, e.g. ${moved.slice(0, 2).map(g => g + ' → ' + guidsOf(T.top2).find(h => h.split('#')[0] === g.split('#')[0])).join(', ')}`);
  check('fixtures contain real BBC #counter shifts between captures', moved.length > 0, `${moved.length} shifted guids`);

  // 1. two real captures (including an intra-feed #1/#9 dup and a republish pubDate bump) + a bumped copy: no duplicates, original date kept
  const r1 = await page.evaluate(T => {
    S.articles.clear(); invalidateDups(); S.settings.keepDays = 3650;
    const feed = { id: 'top', url: 'https://feeds.bbci.co.uk/news/rss.xml', title: 'BBC News', siteUrl: 'https://www.bbc.co.uk/news', folder: '', error: '' };
    S.feeds = [feed]; buildFeedMap();
    const p1 = parseFeed(T.top1, feed.url).items, p2 = parseFeed(T.top2, feed.url).items;
    const n1 = mergeItems(feed, p1);
    const datesBefore = new Map([...S.articles.values()].map(a => [canonUrl(a.link), a.date]));
    const n2 = mergeItems(feed, p2);
    const n3 = mergeItems(feed, parseFeed(T.topBump, feed.url).items);
    const arts = [...S.articles.values()], links = arts.map(a => canonUrl(a.link));
    const repub = p2.find(it => datesBefore.has(canonUrl(it.link)) && it.date > datesBefore.get(canonUrl(it.link)));
    const repubKeptOrigDate = !repub || arts.find(a => canonUrl(a.link) === canonUrl(repub.link))?.date === datesBefore.get(canonUrl(repub.link));
    // what the old key (the raw guid) would have made of the same three fetches
    const oldIds = new Set([T.top1, T.top2, T.topBump].flatMap(x => parseFeed(x, feed.url).items.map(i => i.guid || i.link)));
    return { n1, n2, n3, count: arts.length, uniq: new Set(links).size, oldCount: oldIds.size, hasRepub: !!repub, repubKeptOrigDate };
  }, T);
  check('Top stories: two real captures + a bumped copy make no duplicates', r1.count === r1.uniq && r1.n3 === 0,
    `${r1.n1} then +${r1.n2} then +${r1.n3}: ${r1.count} articles, ${r1.uniq} stories (the raw-guid key gave ${r1.oldCount})`);
  check('republished story keeps its original date (decision 0002)', r1.hasRepub && r1.repubKeptOrigDate);

  // 2. existing articles (old ids, no key yet) are found by address: same id, read/starred/pos/done/full kept, only new stories added
  const r2 = await page.evaluate(T => {
    S.articles.clear(); invalidateDups();
    const feed = S.feedMap.get('top'), items = parseFeed(T.top1, feed.url).items;
    items.forEach((it, i) => { // stored by the old code: id = hash of the raw guid (with its #counter)
      const id = feed.id + ':' + hash(it.guid);
      S.articles.set(id, { id, feedId: feed.id, title: it.title, link: it.link, date: it.date, read: i % 2 === 0, starred: i === 1, pos: i === 2 ? 42 : 0, done: i === 3, full: i === 4 ? '<p>saved</p>' : '', added: 1, lastSeen: 1, html: '', text: '', raw: '' });
    });
    const before = new Map([...S.articles.values()].map(a => [a.id, { read: a.read, starred: a.starred, pos: a.pos, done: a.done, full: a.full }]));
    const n = mergeItems(feed, parseFeed(T.topBump, feed.url).items) + mergeItems(feed, parseFeed(T.top2, feed.url).items);
    const sameIds = [...before.keys()].every(id => S.articles.has(id));
    const kept = [...before].every(([id, s]) => { const a = S.articles.get(id); return a.read === s.read && a.starred === s.starred && a.pos === s.pos && a.done === s.done && a.full === s.full; });
    const freshLinks = new Set(parseFeed(T.top2, feed.url).items.map(it => canonUrl(it.link)).filter(l => !items.some(o => canonUrl(o.link) === l)));
    return { n, fresh: freshLinks.size, sameIds, kept, keyed: [...before.keys()].filter(id => S.articles.get(id).k).length, total: before.size };
  }, T);
  check('migration: stored articles keep their ids and state; only new stories are added', r2.sameIds && r2.kept && r2.fresh > 0 && r2.n === r2.fresh,
    `${r2.n} added (${r2.fresh} new stories in the later capture), ${r2.keyed}/${r2.total} stored articles now keyed`);

  // 2b. one story in two sections of one fetch (#1 and #9): one article, fresh or stored before keys
  const r2b = await page.evaluate(T => {
    S.articles.clear(); invalidateDups();
    const feed = S.feedMap.get('top'), items = parseFeed(T.top1, feed.url).items;
    const twice = x => [...x, { ...x[0], guid: x[0].guid.replace(/#\d+$/, '#9') }];
    const fresh = mergeItems(feed, twice(items));
    S.articles.clear(); invalidateDups();
    const it = items[0], id = feed.id + ':' + hash(it.guid);
    S.articles.set(id, { id, feedId: feed.id, title: it.title, link: it.link, date: it.date, read: true, starred: false, added: 1, lastSeen: 1, html: '', text: '', raw: '' });
    const legacy = mergeItems(feed, twice(parseFeed(T.topBump, feed.url).items));
    const copies = [...S.articles.values()].filter(a => canonUrl(a.link) === canonUrl(it.link));
    return { fresh, n: items.length, legacy, copies: copies.length, read: copies[0]?.read, sameId: copies[0]?.id === id };
  }, T);
  check('one story listed twice in a fetch is one article', r2b.fresh === r2b.n && r2b.copies === 1 && r2b.sameId && r2b.read === true && r2b.legacy === r2b.n - 1,
    `fresh: ${r2b.fresh} for ${r2b.n} stories; over a stored copy: +${r2b.legacy}, ${r2b.copies} copy, read kept`);

  // 3. cross-feed: Top stories + UK show each story once (including in DOM + folder count); reading/unreading syncs; later copy arrives read
  const r3 = await page.evaluate(T => {
    S.articles.clear(); invalidateDups();
    const top = { id: 'top', url: 'https://feeds.bbci.co.uk/news/rss.xml', title: 'BBC News', siteUrl: 'https://www.bbc.co.uk/news', folder: 'News', error: '' };
    const uk = { id: 'uk', url: 'https://feeds.bbci.co.uk/news/uk/rss.xml', title: 'BBC UK', siteUrl: 'https://www.bbc.co.uk/news/uk', folder: 'News', error: '' };
    S.feeds = [top, uk]; buildFeedMap();
    mergeItems(top, parseFeed(T.top1, top.url).items);
    const ukItems = parseFeed(T.uk1, uk.url).items;
    // hold back a story that is shared with Top stories so we always test late arrival
    const topLinks = new Set([...S.articles.values()].map(a => canonUrl(a.link)));
    const lateIdx = ukItems.findIndex(it => topLinks.has(canonUrl(it.link)));
    const [late] = ukItems.splice(lateIdx, 1);
    mergeItems(uk, ukItems);
    S.view = { type: 'all' }; S.settings.filter = 'all'; S.query = '';
    renderList();
    const domRows = document.querySelectorAll('#list .item').length;
    const all = visibleArticles(), links = all.map(a => canonUrl(a.link)), c = counts();
    const shared = [...S.articles.values()].filter(a => a.feedId === 'uk' && topLinks.has(canonUrl(a.link)));
    S.view = { type: 'feed', id: 'uk' };
    const ukView = visibleArticles().length;
    S.view = { type: 'all' };
    // read the UK copy the way the app does (toggle / open / mark read all call syncPairedState)
    const u = shared[0], t = [...S.articles.values()].find(o => o.feedId === 'top' && canonUrl(o.link) === canonUrl(u.link));
    u.read = true; syncPairedState(u, { read: true });
    const otherRead = t.read;
    // unread it back: the other copy becomes unread too
    u.read = false; syncPairedState(u, { read: false });
    const otherUnread = !t.read;
    // the held-back story: read in Top stories first, then it reaches UK
    const tl = [...S.articles.values()].find(o => o.feedId === 'top' && canonUrl(o.link) === canonUrl(late.link));
    tl.read = true; syncPairedState(tl, { read: true });
    mergeItems(uk, [late]);
    const lateCopy = [...S.articles.values()].find(o => o.feedId === 'uk' && canonUrl(o.link) === canonUrl(late.link));
    return { unreadAll: c.total, folderUnread: c.byFolder.get('News'), domRows, shown: all.length, uniq: new Set(links).size, total: S.articles.size - 1, shared: shared.length, ukView, ukCount: ukItems.length, otherRead, otherUnread, lateRead: lateCopy?.read };
  }, T);
  check('cross-feed: All shows each story once (data + DOM)', r3.shown === r3.uniq && r3.domRows === r3.shown && r3.shared > 0, `${r3.shown} rows (${r3.domRows} DOM) for ${r3.total} articles (${r3.shared} stories in both feeds)`);
  check('cross-feed: All and shared Folder unread counts count each story once', r3.unreadAll === r3.shown && r3.folderUnread === r3.shown, `All=${r3.unreadAll}, News=${r3.folderUnread}`);
  check('cross-feed: the UK feed view still lists all of its own', r3.ukView === r3.ukCount, `${r3.ukView}/${r3.ukCount}`);
  check('cross-feed: reading and unreading one copy syncs the other', r3.otherRead === true && r3.otherUnread === true);
  check('cross-feed: a copy arriving after the story was read comes in read', r3.lateRead === true);

  // 4. identity query params preserved; tracking, fragments (numeric + named), scheme & host normalized; single-page #1/#2/#3 safe
  const r4 = await page.evaluate(() => {
    S.articles.clear(); invalidateDups();
    const wp = { id: 'wp', url: 'https://blog.example.org/feed/', title: 'Blog', siteUrl: 'https://blog.example.org/', folder: '', error: '' };
    const bbc = { id: 'bbc', url: 'https://feeds.bbci.co.uk/news/rss.xml', title: 'BBC', siteUrl: 'https://www.bbc.co.uk/news', folder: '', error: '' };
    const log = { id: 'log', url: 'https://example.com/changes.xml', title: 'Changes', siteUrl: 'https://example.com/', folder: '', error: '' };
    S.feeds = [wp, bbc, log]; buildFeedMap();
    const post = (p, src) => ({ guid: `https://blog.example.org/?p=${p}`, link: `https://blog.example.org/?p=${p}&utm_source=${src}&utm_medium=rss&ocid=x&cmpid=y`, title: 'Post ' + p, date: Date.now() - p * 1000, html: '<p>x</p>' });
    const a = mergeItems(wp, [post(123, 'rss'), post(124, 'rss')]);
    const b = mergeItems(wp, [post(123, 'feedly'), post(124, 'inoreader'), post(125, 'rss')]);
    // link-keyed items (?id=) ignore tracking params
    const noGuid = (p, src) => ({ guid: '', link: `https://blog.example.org/archives?id=${p}&utm_campaign=${src}`, title: 'Arch ' + p, date: Date.now(), html: '' });
    const c = mergeItems(wp, [noGuid(7, 'a'), noGuid(8, 'a')]) + mergeItems(wp, [noGuid(7, 'b'), noGuid(8, 'c')]);
    // host/scheme/fragment normalization (bbc.co.uk <-> bbc.com, www./m., http/https, #comments/#1)
    const v1 = { guid: 'http://www.bbc.com/news/articles/chost1?at_medium=RSS#comments', link: 'http://www.bbc.com/news/articles/chost1?at_medium=RSS', title: 'Host test', date: Date.now(), html: '' };
    const v2 = { guid: 'https://m.bbc.co.uk/news/articles/chost1/?at_campaign=rss#1', link: 'https://bbc.co.uk/news/articles/chost1', title: 'Host test', date: Date.now(), html: '' };
    const hAdd = mergeItems(bbc, [v1]) + mergeItems(bbc, [v2]);
    // single-page changelog (#1, #2, #3 in one fetch with different titles stay independent)
    const entry = n => ({ guid: `https://example.com/changes#${n}`, link: 'https://example.com/changes', title: 'Release ' + n, date: Date.now() - n * 864e5, html: '' });
    const d = mergeItems(log, [entry(1), entry(2), entry(3)]) + mergeItems(log, [entry(1), entry(2), entry(3)]);
    S.view = { type: 'all' }; S.settings.filter = 'all'; S.query = '';
    const logAll = visibleArticles().filter(x => x.feedId === 'log').length;
    const r1 = [...S.articles.values()].find(x => x.feedId === 'log' && x.title === 'Release 1');
    r1.read = true; syncPairedState(r1, { read: true });
    const r2Read = [...S.articles.values()].find(x => x.feedId === 'log' && x.title === 'Release 2').read;
    return {
      a, b, c, hAdd, d, logAll, r2Read,
      wp: [...S.articles.values()].filter(x => x.feedId === 'wp').length,
      strip: stripTracking('https://x.org/a?id=5&utm_source=rss&at_medium=RSS#top'),
      keep: stripTracking('https://x.org/a?b=1%202&c=3'),
      canonEq: canonUrl('http://www.bbc.com/news/articles/c1/?at_medium=RSS#comments') === canonUrl('https://bbc.co.uk/news/articles/c1#2'),
    };
  });
  check('?p=123 / ?p=124 stay two articles; tracking changes add nothing', r4.a === 2 && r4.b === 1, `+${r4.a}, then +${r4.b} (only ?p=125)`);
  check('link-keyed items (?id=) ignore tracking parameters', r4.c === 2 && r4.wp === 5, `+${r4.c}, ${r4.wp} in the feed`);
  check('host (bbc.com↔bbc.co.uk, www./m.), scheme & named/numeric fragments normalize', r4.hAdd === 1 && r4.canonEq, `+${r4.hAdd}`);
  check('one page with #1 #2 #3 entries in one fetch stays three independent rows', r4.d === 3 && r4.logAll === 3 && r4.r2Read === false, `+${r4.d}, all=${r4.logAll}, r2Read=${r4.r2Read}`);
  check('stripTracking keeps identity parameters and encoding', r4.strip === 'https://x.org/a?id=5#top' && r4.keep === 'https://x.org/a?b=1%202&c=3', `${r4.strip} | ${r4.keep}`);

  // 5. one-time versioned cleanup at load: oldest kept, read/starred/pos/full carried over, HA starChanged called, cross-feed read synced
  await page.evaluate(async () => {
    const top = { id: 'top', url: 'https://feeds.bbci.co.uk/news/rss.xml', title: 'BBC News', siteUrl: 'https://www.bbc.co.uk/news', folder: '', error: '', lastFetched: Date.now() };
    const uk = { id: 'uk', url: 'https://feeds.bbci.co.uk/news/uk/rss.xml', title: 'BBC UK', siteUrl: 'https://www.bbc.co.uk/news/uk', folder: '', error: '', lastFetched: Date.now() };
    localStorage.setItem('feedme.feeds', JSON.stringify([top, uk])); localStorage.setItem('feedme.picked', '1');
    localStorage.setItem('feedme.schema', '1'); // from before migration 2 (dedupeStored)
    localStorage.setItem('feedme.stars', JSON.stringify({ 'top:s2': { on: 1, at: 100 } }));
    const L = 'https://www.bbc.co.uk/news/articles/cq1jjlkn8254o?at_medium=RSS&at_campaign=rss', t0 = Date.UTC(2026, 11, 21, 12);
    const rec = (id, feedId, o) => ({ id, feedId, title: 'Story', link: L, date: t0, read: false, starred: false, added: t0, lastSeen: t0, html: '<p>x</p>', text: 'x', raw: '', ...o });
    const recs = [
      rec('top:old', 'top', { added: t0 }),                                         // the oldest
      rec('top:#1', 'top', { added: t0 + 6e5, read: true }),                         // read in a later batch
      rec('top:#2', 'top', { added: t0 + 12e5, full: '<p>full</p>', fullWords: 900, offline: true, pos: 0 }),
      rec('uk:a', 'uk', { added: t0 + 1 }),                                         // other feed: stays, becomes read
      rec('top:s1', 'top', { link: 'https://www.bbc.co.uk/news/articles/cxyz?at_medium=RSS', title: 'Starred', added: t0 + 5 }),
      rec('top:s2', 'top', { link: 'http://www.bbc.com/news/articles/cxyz#comments', title: 'Starred', added: t0 + 9, starred: true }),
      rec('top:p1', 'top', { link: 'https://www.bbc.co.uk/news/articles/cpos', title: 'Pos', added: t0, pos: 0 }),
      rec('top:p2', 'top', { link: 'https://www.bbc.co.uk/news/articles/cpos#3', title: 'Pos', added: t0 + 7, pos: 120 }),
      rec('top:solo', 'top', { link: 'https://www.bbc.co.uk/news/articles/csolo', title: 'Solo' }),
      rec('log:c1', 'top', { link: 'https://example.com/changes', title: 'Release 1', date: t0, read: true }),
      rec('log:c2', 'top', { link: 'https://example.com/changes', title: 'Release 2', date: t0 + 3 * 864e5, read: false }),
    ];
    await new Promise(res => { const tx = DB.db.transaction('articles', 'readwrite'), st = tx.objectStore('articles'); st.clear(); recs.forEach(r => st.put(r)); tx.oncomplete = res; });
  });
  // enable haHosted() on reload to verify starChanged updates feedme.stars for carried-over & removed stars
  await page.addInitScript(() => { window.native = { ha: 'http://127.0.0.1', caps: [] }; });
  await page.reload();
  await page.waitForFunction(() => typeof S !== 'undefined' && S.ready);
  await page.waitForTimeout(300);
  const r5 = await page.evaluate(async () => {
    const stored = await DB.all(), g = id => S.articles.get(id);
    const stars = JSON.parse(localStorage.getItem('feedme.stars') || '{}');
    return { ids: [...S.articles.keys()].sort(), storedIds: stored.map(a => a.id).sort(), keep: g('top:old'), uk: g('uk:a'), s1: g('top:s1'), s2: !!g('top:s2'), p: g('top:p1'), c2: g('log:c2'), stars, schema: lsGet('feedme.schema', 0) === MIGRATIONS.length, oldFlag: localStorage.getItem('feedme.dedup') };
  });
  check('cleanup: same-feed copies collapse to the oldest', r5.ids.join() === 'log:c1,log:c2,top:old,top:p1,top:s1,top:solo,uk:a' && r5.storedIds.join() === r5.ids.join(), r5.ids.join(' '));
  check('cleanup: separate entries on one page (different title and day) stay independent', !!r5.c2 && r5.c2.read === false);
  check('cleanup: read and full text carry over', r5.keep.read === true && r5.keep.full === '<p>full</p>' && r5.keep.fullWords === 900 && r5.keep.offline === true);
  check('cleanup: star carries over to oldest (bbc.com = bbc.co.uk) and HA starChanged syncs both ids', r5.s1?.starred === true && !r5.s2 && r5.stars['top:s1']?.on === 1 && r5.stars['top:s2']?.on === 0);
  check('cleanup: listening position carries over', r5.p?.pos === 120);
  check('cleanup: the copy in another feed stays, and is read', r5.uk?.read === true);
  check('cleanup: runs once (a migration: feedme.schema is current)', r5.schema && r5.oldFlag === null);
  await page.evaluate(() => { S.view = { type: 'all' }; S.settings.filter = 'all'; });
  const r6 = await page.evaluate(() => visibleArticles().map(a => a.id));
  check('list after cleanup: the story in two feeds is one row', r6.filter(id => id === 'top:old' || id === 'uk:a').length === 1, r6.join(' '));

  check('no page errors', errors.length === 0, errors.join(' | '));
  await browser.close();
} catch (e) { console.error(e); failed++; }
finally { server.kill(); }
console.log(failed ? `${failed} check(s) failed` : 'all checks passed');
process.exit(failed ? 1 : 0);

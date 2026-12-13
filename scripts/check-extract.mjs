#!/usr/bin/env node
// Checks the full-article extractor (extractArticle and its tidyLead step in index.html) in a real browser engine.
//
//   node scripts/check-extract.mjs                       # synthetic cases: what must go, and what must stay
//   node scripts/check-extract.mjs --pages DIR --base OLD.html
//       # also saved article pages (DIR/*.html, named <site><n>.html): NPR, Wired and Ars Technica pages must come out
//       # exactly as OLD.html's extractor makes them (the behaviour PR #14 set up); the rest are listed when they change
//
// Needs Playwright (NODE_PATH pointing at a node_modules that has it). Exits non-zero if a check fails.
import { createRequire } from 'node:module';
import { readFileSync, readdirSync } from 'node:fs';
import { fileURLToPath, pathToFileURL } from 'node:url';
import { dirname, join, resolve } from 'node:path';

const require = createRequire(import.meta.url);
const { chromium } = require('playwright');
const here = dirname(fileURLToPath(import.meta.url));
const args = process.argv.slice(2), opt = k => { const i = args.indexOf(k); return i >= 0 ? args[i + 1] : null; };
const page = resolve(here, '..', 'index.html');

const P = n => `<p>${'This is a real paragraph of the story, long enough to count as its text. '.repeat(n)}</p>`;
const story = P(2) + P(2) + P(2) + P(2) + P(2) + P(2);
const art = (lead, rest = story) => `<!doctype html><html><head><title>Fixture story title here | Site</title><meta property="og:title" content="Fixture story title here"></head><body><article>${lead}${rest}</article></body></html>`;
// [name, page html, must contain (in the result's HTML or text), must not contain]
const cases = [
  ['NPR lead picture stays whole', art('<div class="imagewrap"><picture><source srcset="https://e.org/a.webp" type="image/webp"><img src="https://e.org/a.jpg" alt="A meteor"></picture></div><div class="caption"><p>A meteor over the valley. <span class="credit">Photo Agency</span></p></div>'),
    ['a.jpg', 'A meteor over the valley'], []],
  ['Ars lead image inside a link stays', art('<a href="https://e.org/full.jpg" class="lead-image"><img src="https://e.org/lead.jpg" alt=""></a>'), ['lead.jpg'], []],
  ['a standalone image, picture and embed before the text stay', art('<img src="https://e.org/one.jpg" alt=""><picture><img src="https://e.org/two.jpg" alt=""></picture><iframe src="https://www.youtube.com/embed/abc"></iframe>'),
    ['one.jpg', 'two.jpg', 'youtube'], []],
  ['a short lede "Home prices rose…" stays', art('<p>Home prices rose again in November.</p>'), ['Home prices rose again'], []],
  ['a short lede "By the end of the day…" stays', art('<p>By the end of the day, the market had recovered.</p>'), ['By the end of the day'], []],
  ['a lede with a <time> in it stays', art('<p>On <time datetime="2026-12-01">December 1</time> the council voted.</p>'), ['the council voted'], []],
  ['an emphasised standfirst stays', art('<p><em>A short standfirst in italics.</em></p>'), ['A short standfirst in italics'], []],
  ['an editor\'s note stays', art('<p><strong>Editor\'s note:</strong> updated with comment.</p>'), ["Editor's note", 'updated with comment'], []],
  ['"candidate" and "live-update" classes aren\'t dates', art('<div class="candidate-list">Seven candidates are standing.</div><div class="live-update">A live update in short.</div>'),
    ['Seven candidates are standing', 'A live update in short'], []],
  ['line breaks and rules stay', art('<p>First line<br>second line</p><hr>'), ['<br', '<hr'], []],
  ['BBC byline block goes', art('<div data-component="byline-block"><span>By Jane Smith</span><span>Published <time datetime="2026-12-12">2 hours ago</time></span></div>'), [], ['Jane Smith', 'Published']],
  ['save and share buttons go', art('<div class="article-share">SaveShare</div>'), [], ['SaveShare']],
  ['a "Published On" line goes', art('<div class="article-dates">Published On 12 Dec 2026</div>'), [], ['Published On']],
  ['a breadcrumb with the title goes', art('<div class="crumbs">Home Fixture story title here Read Later</div>'), [], ['Read Later']],
  ['a standfirst repeated right after itself is kept once', art('<div class="dek">The same short standfirst twice.</div><div class="dek">The same short standfirst twice.</div>'), ['The same short standfirst twice'], []],
  ['nothing after the story starts is touched', art('', story + '<div class="byline">By Jane Smith</div>' + P(1)), ['By Jane Smith'], []],
  ['Wired: every story part and its .paywall paragraphs are kept, the offers sign-off goes',
    '<!doctype html><html><head><title>W</title></head><body><div class="body body__container article__body"><div class="body__inner-container">' + P(3) + '<p class="paywall">Paywall-classed paragraph one, which is still the story and has enough words to count.</p></div></div><div class="ad">Ad</div><div class="body body__container article__body"><div class="body__inner-container">' + P(3) + '<p class="paywall">Paywall-classed paragraph two, still the story, also with enough words in it to count.</p><p><a href="https://www.wired.com/v2/offers/x">Subscribe Today</a></p></div></div></body></html>',
    ['Paywall-classed paragraph one', 'Paywall-classed paragraph two'], ['Subscribe Today']],
  ['a short lede in a div stays when the page has no title', art('<div class="lede">Talks resume in Cairo today.</div>').replace(/<title>.*?<\/title><meta[^>]*>/, ''),
    ['Talks resume in Cairo today'], []],
  ['a short lede in a div that names a short title stays', art('<div class="intro">Talks in Cairo resume today.</div>').replace('Fixture story title here | Site', 'Cairo | Site').replace('content="Fixture story title here"', 'content="Cairo"'),
    ['Talks in Cairo resume today'], []],
  ['NPR: caption toggles and the duplicate credit go',
    art('<div class="credit-caption"><div class="caption"><p>Caption text here.</p><b class="hide-caption">hide caption</b></div><span class="credit">Agency</span><b class="toggle-caption">toggle caption</b></div>'),
    ['Caption text here'], ['hide caption', 'toggle caption']],
];

const pagesDir = opt('--pages'), base = opt('--base');
const b = await chromium.launch();
async function extractor(file) {
  const p = await b.newPage();
  await p.goto(pathToFileURL(file).href);
  await p.waitForFunction(() => typeof extractArticle === 'function');
  return (html, url) => p.evaluate(([h, u]) => { const x = extractArticle(h, u); if (!x) return null; const d = document.createElement('div'); d.innerHTML = x.html; return { html: x.html, text: d.textContent.replace(/\s+/g, ' ').trim(), words: x.words }; }, [html, url]);
}
const ex = await extractor(page);
let failed = 0;
for (const [name, html, must, mustNot] of cases) {
  const r = await ex(html, 'https://example.org/story');
  const hay = r ? r.html + ' ' + r.text : '';
  const missing = must.filter(m => !hay.includes(m)), extra = mustNot.filter(m => hay.includes(m));
  const ok = r && !missing.length && !extra.length;
  if (!ok) failed++;
  console.log(`${ok ? 'PASS' : 'FAIL'} ${name}${ok ? '' : ` — missing ${JSON.stringify(missing)}, still there ${JSON.stringify(extra)}${r ? '' : ', nothing extracted'}`}`);
}
if (pagesDir && base) {
  const old = await extractor(resolve(base));
  for (const f of readdirSync(pagesDir).filter(f => f.endsWith('.html')).sort()) {
    const html = readFileSync(join(pagesDir, f), 'utf8');
    const url = (/<link rel="canonical" href="([^"]+)"/.exec(html) || /<meta property="og:url" content="([^"]+)"/.exec(html) || [])[1] || 'https://example.org/';
    const [a, n] = [await old(html, url), await ex(html, url)];
    const same = JSON.stringify(a) === JSON.stringify(n);
    const locked = /^(npr|wired|ars)/.test(f);
    if (locked && !same) failed++;
    console.log(`${locked ? (same ? 'PASS' : 'FAIL') : same ? 'same' : 'diff'} ${f}${locked ? ' (must match the base)' : ''}${same ? '' : ` — ${a?.words}w → ${n?.words}w; starts "${(n?.text || '').slice(0, 90)}"`}`);
  }
}
await b.close();
console.log(failed ? `${failed} FAILED` : 'ALL PASS');
process.exit(failed ? 1 : 0);

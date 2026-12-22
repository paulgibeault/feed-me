#!/usr/bin/env node
// Checks parseFeed (index.html) against the fixtures in scripts/fixtures/parse/, in Playwright WebKit (offline):
// RSS 2.0, Atom (with a YouTube entry), JSON Feed, a podcast with an enclosure and chapter times in its notes
// (read by episodeChapters), XML with unescaped & and HTML entities (repaired), and input that must be refused
// (truncated XML, an HTML page, broken JSON).
//
//   npm run check:parse      (or NODE_PATH=<a node_modules with playwright> node scripts/check-parse.mjs)
//
// Exits non-zero if a check fails.
import { readFileSync } from 'node:fs';
import { fileURLToPath, pathToFileURL } from 'node:url';
import { dirname, join, resolve } from 'node:path';
import { webkit } from './playwright.mjs';

const here = dirname(fileURLToPath(import.meta.url));
const pageUrl = pathToFileURL(resolve(here, '..', 'index.html')).href;
const fx = n => readFileSync(join(here, 'fixtures', 'parse', n), 'utf8');
const FEED = 'https://feed.example/feed'; // the URL each fixture is "fetched" from
const at = iso => Date.parse(iso);

let failed = 0, passed = 0;
const eq = (name, got, want) => {
  const ok = JSON.stringify(got) === JSON.stringify(want);
  if (ok) passed++; else failed++;
  console.log(`${ok ? 'ok  ' : 'FAIL'} ${name}${ok ? '' : `\n     got  ${JSON.stringify(got)}\n     want ${JSON.stringify(want)}`}`);
};
const ok = (name, cond, extra = '') => { if (cond) passed++; else failed++; console.log(`${cond ? 'ok  ' : 'FAIL'} ${name}${cond || !extra ? '' : ' — ' + extra}`); };

const browser = await webkit.launch();
try {
  const page = await browser.newPage();
  const errors = []; page.on('pageerror', e => errors.push(e.message));
  await page.route('**/*', r => r.request().url().startsWith('file:') ? r.continue() : r.abort());
  await page.goto(pageUrl);
  await page.waitForFunction(() => typeof parseFeed === 'function' && typeof episodeChapters === 'function');
  const parse = (text, base = FEED) => page.evaluate(([t, b]) => {
    try {
      const r = parseFeed(t, b);
      r.items.forEach(i => { i.chapters = episodeChapters(i, i.dur); });
      return r;
    } catch (e) { return { threw: e.message }; }
  }, [text, base]);

  // RSS 2.0
  {
    const r = await parse(fx('rss2.xml')), [a, b, v, bad] = r.items;
    eq('rss: channel', [r.title, r.link, r.desc, r.art], ['Example News & Views', 'https://news.example/', 'Stories from the example newsroom', 'https://news.example/logo.png']);
    eq('rss: item count', r.items.length, 4);
    eq('rss: item 1 fields', [a.guid, a.title, a.link, a.date, a.author, a.image],
      ['news-example-0001', 'First story – with an entity', 'https://news.example/2026/12/first-story', at('2026-12-21T09:30:00Z'), 'Jane Reporter', 'https://news.example/img/first.jpg']);
    eq('rss: content:encoded wins over description', a.html, '<p>The <strong>full</strong> text of the first story.</p>');
    eq('rss: item 2 link from a permalink guid, EST date, "email (Name)" author', [b.link, b.date, b.author],
      ['https://news.example/2026/12/second-story', at('2026-12-20T23:00:00Z'), 'News Desk']);
    eq('rss: escaped description becomes HTML', b.html, '<p>Only a description, escaped.</p>');
    eq('rss: YouTube link gives the video id; no date is 0', [v.video, v.date], ['dQw4w9WgXcQ', 0]);
    eq('rss: javascript: link dropped', bad.link, '');
    ok('rss: no audio on articles', r.items.every(i => !i.audio));
  }

  // Atom
  {
    const r = await parse(fx('atom.xml')), [a, b, y] = r.items;
    eq('atom: feed', [r.title, r.link, r.desc, r.author], ['Example Atom Blog', 'https://blog.example/', 'Notes in Atom', 'Alex Writer']);
    eq('atom: item count', r.items.length, 3);
    eq('atom: entry 1 fields', [a.guid, a.title, a.link, a.date, a.author],
      ['tag:blog.example,2026:one', 'Atom & entry one', 'https://feed.example/posts/one', at('2026-12-20T08:00:00Z'), 'Alex Writer, Sam Editor']);
    eq('atom: html content wins over summary', a.html, '<p>Content of <em>one</em>.</p>');
    eq('atom: entry 2 link without rel, updated as the date', [b.link, b.date], ['https://blog.example/posts/two', at('2026-12-19T11:00:00Z')]);
    ok('atom: text summary is escaped and split into paragraphs', /First paragraph\.<\/p><p>Second paragraph &lt;not a tag&gt;\./.test(b.html), b.html);
    eq('atom: YouTube entry', [y.video, y.short, y.image, y.date], ['abcdefghijk', false, 'https://i.ytimg.com/vi/abcdefghijk/hqdefault.jpg', at('2026-12-18T12:00:00Z')]);
    eq('atom: media:description becomes linked HTML', y.html, '<p>Video description with a link <a href="https://example.org/more">https://example.org/more</a></p>');
  }

  // JSON Feed
  {
    const r = await parse(fx('jsonfeed.json')), [a, b, e] = r.items;
    eq('json: feed', [r.title, r.link, r.desc, r.author, r.art], ['Example JSON Feed', 'https://json.example/', 'A JSON Feed', 'Jo Json', 'https://json.example/icon.png']);
    eq('json: item count', r.items.length, 3);
    eq('json: item 1 fields', [a.guid, a.title, a.link, a.date, a.author, a.image, a.html],
      ['1', 'JSON item with HTML', 'https://json.example/posts/1', at('2026-12-21T12:00:00Z'), 'Jo Json', 'https://json.example/img/1.jpg', '<p>Hello <b>JSON</b>.</p>']);
    eq('json: numeric id as a string, relative url, date_modified, escaped content_text', [b.guid, b.link, b.date, b.html],
      ['2', 'https://feed.example/posts/2', at('2026-12-20T07:00:00Z'), '<p>Plain &lt;text&gt; here.</p>']);
    eq('json: audio attachment chosen over the image one, duration rounded', [e.audio, e.dur, !!e.mediaVideo], ['https://cdn.json.example/ep3.mp3', 1830, false]);
  }

  // podcast
  {
    const r = await parse(fx('podcast.xml')), [a, b, v] = r.items;
    eq('podcast: channel', [r.title, r.author, r.art], ['The Example Podcast', 'Pat Host', 'https://pod.example/artwork.jpg']);
    eq('podcast: enclosure and itunes:duration h:mm:ss', [a.audio, a.dur, a.date], ['https://cdn.pod.example/ep42.mp3?src=rss', 3723, at('2026-12-18T05:00:00Z')]);
    eq('podcast: show artwork stands in for the episode image', [a.image, b.image], ['https://pod.example/artwork.jpg', 'https://pod.example/artwork.jpg']);
    eq('podcast: chapters from the show notes', a.chapters,
      [{ t: 0, label: 'Intro' }, { t: 330, label: 'The main topic' }, { t: 765, label: 'Listener questions' }, { t: 3660, label: 'Outro' }]);
    eq('podcast: untyped .m4a enclosure, duration in seconds, itunes:summary as linked HTML', [b.audio, b.dur, b.chapters.length, /<a href="https:\/\/pod\.example\/notes\/41">/.test(b.html)],
      ['https://cdn.pod.example/ep41.m4a', 2730, 0, true]);
    eq('podcast: video enclosure is a direct video', [v.audio, v.mediaVideo], ['https://cdn.pod.example/v1.mp4', true]);
  }

  // malformed and odd input
  {
    const r = await parse(fx('malformed-entities.xml'));
    eq('malformed: unescaped & and HTML entities repaired', r.threw ? r.threw : [r.title, r.link, r.desc, r.items[0]?.title, r.items[0]?.link],
      ['Broken Entities — Feed', 'https://broken.example/?a=1&b=2', 'Unescaped & ampersands and HTML entities like é ©', 'Café & bar & grill', 'https://broken.example/item?id=1&ref=rss']);
    eq('malformed: truncated XML is refused', (await parse(fx('malformed-unclosed.xml'))).threw, 'Not a valid feed');
    eq('malformed: an HTML page is refused', (await parse(fx('not-a-feed.html'))).threw, 'Not a valid feed');
    ok('malformed: broken JSON is refused', !!(await parse('{"items": [')).threw);
    eq('malformed: JSON without items is refused', (await parse('{"title": "x"}')).threw, 'Not a valid feed');
    eq('malformed: empty input is refused', (await parse('')).threw, 'Not a valid feed');
    const bom = await parse('﻿\n  <?xml version="1.0"?><rss version="2.0"><channel><title>BOM feed</title><item><title>Only item</title><guid>bom-1</guid></item></channel></rss>');
    eq('a byte-order mark and leading whitespace are skipped', bom.threw || [bom.title, bom.items.map(i => i.guid)], ['BOM feed', ['bom-1']]);
  }
  ok('no page errors', !errors.length, errors.join('; '));
} finally {
  await browser.close();
}
console.log(failed ? `${failed} FAILED, ${passed} passed` : `all ${passed} checks passed`);
process.exit(failed ? 1 : 0);

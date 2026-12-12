#!/usr/bin/env node
// Fetches every starter feed offered on first launch (the <script id="starter-feeds"> block in index.html) and fails
// if one doesn't answer 200, isn't a readable RSS/Atom document, has no items, has had nothing new for STALE_DAYS, or
// (podcasts) names an episode that isn't on https, which the app can't play. Node built-ins only.
// Usage: node scripts/check-starter-feeds.mjs [index.html]
import { readFileSync } from 'node:fs';
import { fileURLToPath } from 'node:url';

const STALE_DAYS = 60;
const file = process.argv[2] || fileURLToPath(new URL('../index.html', import.meta.url));
const m = readFileSync(file, 'utf8').match(/<script type="application\/json" id="starter-feeds">([\s\S]*?)<\/script>/);
if (!m) { console.error('no <script id="starter-feeds"> block in ' + file); process.exit(2); }
const topics = JSON.parse(m[1]);

const decode = s => s.replace(/<!\[CDATA\[([\s\S]*?)\]\]>/g, '$1').replace(/&amp;/g, '&').trim();
async function check(f) {
  const bad = [];
  if (!/^https:\/\//.test(f.url)) bad.push('not https');
  let res, text;
  try {
    res = await fetch(f.url, { redirect: 'follow', signal: AbortSignal.timeout(20000),
      headers: { 'User-Agent': 'Mozilla/5.0 (compatible; FeedMe/1.0; +RSS reader)', Accept: 'application/rss+xml, application/atom+xml, application/xml;q=0.9, */*;q=0.5' } });
    text = await res.text();
  } catch (e) { return [`fetch failed: ${e.cause?.code || e.message}`]; }
  if (res.status !== 200) return [`HTTP ${res.status}`];
  if (!res.url.startsWith('https://')) bad.push('redirected to ' + res.url);
  const body = text.replace(/^﻿/, '').replace(/<!--[\s\S]*?-->/g, '');
  const root = body.match(/<(rss|feed|rdf:RDF)[\s>]/)?.[1];
  if (!root || !new RegExp(`</${root}>\\s*$`).test(body.trim())) return [...bad, 'not a complete RSS/Atom document'];
  const items = body.match(/<(item|entry)[\s>][\s\S]*?<\/\1>/g) || [];
  if (!items.length) return [...bad, 'no items'];
  const dates = items.map(i => Date.parse(decode(i.match(/<(pubDate|published|updated|dc:date)>([\s\S]*?)<\/\1>/)?.[2] || ''))).filter(t => !isNaN(t));
  const newest = dates.length ? Math.max(...dates) : NaN;
  if (isNaN(newest)) bad.push('no item dates');
  else if (Date.now() - newest > STALE_DAYS * 864e5) bad.push(`stale: newest item ${new Date(newest).toISOString().slice(0, 10)}`);
  const enclosures = items.map(i => i.match(/<enclosure[^>]*\surl="([^"]+)"/)?.[1]).filter(Boolean);
  if (f.podcast && !enclosures.length) bad.push('podcast with no enclosures');
  const http = enclosures.filter(u => !/^https:/.test(decode(u)));
  if (http.length) bad.push(`${http.length} enclosure(s) not on https, e.g. ${decode(http[0])}`);
  f.summary = `${items.length} items, newest ${isNaN(newest) ? '?' : Math.round((Date.now() - newest) / 864e5) + 'd ago'}${enclosures.length ? `, ${enclosures.length} episodes` : ''}`;
  return bad;
}

let failed = 0;
const all = topics.flatMap(t => t.feeds.map(f => ({ ...f, topic: t.topic })));
const results = await Promise.all(all.map(async f => [f, await check(f)]));
for (const [f, bad] of results) {
  if (bad.length) failed++;
  console.log(`${bad.length ? 'FAIL' : 'ok  '} ${f.topic} / ${f.title}  ${f.url}  ${bad.length ? bad.join('; ') : f.summary}`);
}
console.log(`${all.length - failed} of ${all.length} starter feeds passed`);
process.exit(failed ? 1 : 0);

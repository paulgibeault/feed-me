'use strict';

/* ---------- utilities ---------- */
const $ = (s, r = document) => r.querySelector(s);
const $$ = (s, r = document) => [...r.querySelectorAll(s)];
const esc = s => String(s ?? '').replace(/[&<>"']/g, c => ({ '&': '&amp;', '<': '&lt;', '>': '&gt;', '"': '&quot;', "'": '&#39;' }[c]));
function fnv(s, seed) { let h = seed; for (let i = 0; i < s.length; i++) { h ^= s.charCodeAt(i); h = Math.imul(h, 0x01000193); } return (h >>> 0).toString(36); }
const hash = s => fnv(s, 0x811c9dc5) + fnv(s, 0x2b8e3f1d);
const host = u => { try { return new URL(u).hostname.replace(/^www\./, ''); } catch { return ''; } };
const absUrl = (u, base) => { try { return new URL(u, base).href; } catch { return ''; } };
const safeUrl = (u, base, { mailto = false, localImg = false } = {}) => {
  if (typeof u !== 'string' || !u.trim()) return '';
  const v = absUrl(u.trim(), base);
  return /^https?:\/\//i.test(v) || (mailto && /^mailto:/i.test(v)) || (localImg && /^feedme-img:\/\//i.test(v)) ? v : '';
};
// Spec-compliant srcset parser: preserves commas inside CDN URLs (Substack, Cloudinary, Cloudflare)
// when not followed by whitespace.
function mapSrcset(raw, fn) {
  const s = String(raw || ''), out = [];
  let i = 0;
  while (i < s.length) {
    while (i < s.length && /[\s,]/.test(s[i])) i++;
    if (i >= s.length) break;
    const u0 = i;
    while (i < s.length && !/\s/.test(s[i])) i++;
    let u = s.slice(u0, i), desc = '';
    if (u.endsWith(',')) {
      u = u.replace(/,+$/, '');
    } else {
      while (i < s.length && /\s/.test(s[i])) i++;
      let d0 = i, parens = 0;
      while (i < s.length && (parens > 0 || s[i] !== ',')) {
        if (s[i] === '(') parens++; else if (s[i] === ')' && parens > 0) parens--;
        i++;
      }
      desc = s.slice(d0, i).trim();
      if (i < s.length && s[i] === ',') i++;
    }
    if (!u) continue;
    const mapped = fn(u);
    if (mapped) out.push(desc ? `${mapped} ${desc}` : mapped);
  }
  return out.join(', ');
}
// true for a page served over http(s) (a development copy loaded into the app, the web checks); false for the page
// bundled in the iPhone app (feedme-app://app/), which has no web address (YouTube's player needs one: YT_WRAP)
const WEB_PAGE = /^https?:$/.test(location.protocol);
// the current iPhone app (the bundled page, or a development copy loaded into it): see the "app" class at the top
const IN_APP = !!window.native?.caps?.includes('auth');
const nativeHas = cap => !!window.native?.caps?.includes(cap);
// Every call to the app goes through native.call. One the app never answers rejects after its timeout (30 s unless
// given), so nothing on the page waits on it for ever (a hung icon.save holding one of the three icon slots, say).
// timeout 0: no limit, for calls that wait on the person (signing in) or that the app answers by reloading the page.
const NATIVE_TIMEOUT = 30e3;
const native = {
  call(name, args = {}, { timeout = NATIVE_TIMEOUT } = {}) {
    let p;
    try { p = window.native.call(name, args); } catch (e) { return Promise.reject(e); }
    if (!timeout) return p;
    p.catch(() => {}); // an answer after the timeout goes nowhere
    let timer;
    const late = new Promise((_, no) => { timer = setTimeout(() => no(Object.assign(new Error('Timed out'), { name: 'TimeoutError', method: name })), timeout); });
    return Promise.race([p, late]).finally(() => clearTimeout(timer));
  },
};
const isNarrow = () => matchMedia('(max-width:1180px)').matches;
const isPhone = () => matchMedia('(max-width:760px)').matches;
// scrolling glides, unless Reduce Motion is on
const smooth = () => matchMedia('(prefers-reduced-motion: reduce)').matches ? 'auto' : 'smooth';
const typing = () => { const e = document.activeElement; return e && (e.isContentEditable || /^(INPUT|TEXTAREA|SELECT)$/.test(e.tagName)); };

/* ---------- parsing ---------- */
function repairXml(text) {
  const t = document.createElement('textarea');
  return text
    .replace(/&(?!(?:amp|lt|gt|quot|apos);|#\d+;|#x[0-9a-f]+;)([a-z][a-z0-9]*);/gi, (m, n) => { t.innerHTML = m; return t.value !== m ? `&#${t.value.codePointAt(0)};` : `&amp;${n};`; })
    .replace(/&(?![a-z][a-z0-9]*;|#\d+;|#x[0-9a-f]+;)/gi, '&amp;');
}
const kids = (el, ...names) => el ? [...el.children].filter(c => names.includes(c.nodeName.toLowerCase())) : [];
const kid = (el, ...names) => { for (const n of names) { const k = kids(el, n)[0]; if (k) return k; } return null; };
const txt = (el, ...names) => (kid(el, ...names)?.textContent || '').trim();
function parseDate(s) {
  if (!s) return 0;
  let t = Date.parse(s);
  if (isNaN(t)) t = Date.parse(s.replace(/\s+[A-Z]{2,4}$/, ''));
  return isNaN(t) ? 0 : t;
}
function decodeText(s) { const t = document.createElement('textarea'); t.innerHTML = s; return t.value.replace(/\s+/g, ' ').trim(); }

function parseFeed(text, baseUrl) {
  text = text.replace(/^﻿/, '').trim();
  if (text[0] === '{') return parseJsonFeed(JSON.parse(text), baseUrl);
  let doc = new DOMParser().parseFromString(text, 'application/xml');
  if (doc.querySelector('parsererror')) doc = new DOMParser().parseFromString(repairXml(text), 'application/xml');
  if (doc.querySelector('parsererror')) throw new Error('Not a valid feed');
  const root = doc.documentElement, rn = root.localName.toLowerCase();
  const out = { title: '', link: '', desc: '', author: '', art: '', items: [] };
  if (rn === 'feed') {
    out.title = decodeText(txt(root, 'title'));
    out.link = atomLink(root, baseUrl);
    out.desc = decodeText(txt(root, 'subtitle'));
    out.author = kids(root, 'author').map(a => txt(a, 'name')).filter(Boolean).join(', ');
    for (const e of kids(root, 'entry')) {
      const c = kid(e, 'content'), s = kid(e, 'summary'), link = atomLink(e, baseUrl);
      out.items.push({
        guid: txt(e, 'id'), title: decodeText(txt(e, 'title')), link,
        date: parseDate(txt(e, 'published', 'updated', 'issued', 'modified')),
        author: kids(e, 'author').map(a => txt(a, 'name')).filter(Boolean).join(', '),
        html: atomHtml(c) || atomHtml(s) || textHtml(txt(kid(e, 'media:group') || e, 'media:description')), image: mediaImage(e, baseUrl),
        video: ytValid(txt(e, 'yt:videoid')) || ytId(link), short: /youtube\.com\/shorts\//.test(link),
      });
    }
  } else if (rn === 'rss' || rn === 'rdf') {
    const ch = kid(root, 'channel') || root;
    out.title = decodeText(txt(ch, 'title'));
    out.link = safeUrl(txt(ch, 'link'), baseUrl);
    out.desc = txt(ch, 'description') || txt(ch, 'itunes:summary');
    out.author = decodeText(txt(ch, 'itunes:author', 'author', 'dc:creator'));
    const items = rn === 'rss' ? kids(ch, 'item') : kids(root, 'item');
    for (const it of items) {
      const guid = txt(it, 'guid');
      let link = txt(it, 'link') || (/^https?:/.test(guid) ? guid : '') || atomLink(it, baseUrl);
      let author = txt(it, 'dc:creator', 'author');
      author = author.replace(/^\S+@\S+\s*\((.*)\)$/, '$1');
      const safeLink = safeUrl(link, baseUrl);
      out.items.push({
        ...mediaAudio(it, baseUrl),
        guid, title: decodeText(txt(it, 'title')), link: safeLink,
        date: parseDate(txt(it, 'pubdate', 'dc:date', 'a10:updated', 'published')),
        author, html: txt(it, 'content:encoded') || txt(it, 'description') || textHtml(txt(it, 'itunes:summary')) || textHtml(txt(kid(it, 'media:group') || it, 'media:description')), image: mediaImage(it, baseUrl),
        video: ytId(safeLink),
      });
    }
    // show artwork stands in for episodes without their own
    const art = safeUrl(kid(ch, 'itunes:image')?.getAttribute('href') || txt(kid(ch, 'image'), 'url'), baseUrl);
    out.art = art;
    if (art) for (const i of out.items) if (i.audio && !i.image) i.image = art;
  } else throw new Error('Not a valid feed');
  return out;
}
const isShort = it => !!it.short || /youtube\.com\/shorts\//.test(it.link || '');
const ytValid = id => /^[\w-]{11}$/.test(id || '') ? id : '';
// a YouTube feed's address (YT_FEED_RE), and a channel's, with its id (YT_CHANNEL_FEED_RE: [1]); ytFeedUrl makes one
const YT_FEED_RE = /^https?:\/\/(?:www\.)?youtube\.com\/feeds\//i;
const YT_CHANNEL_FEED_RE = /^https?:\/\/(?:www\.)?youtube\.com\/feeds\/videos\.xml\?channel_id=(UC[\w-]{22})$/i;
// YouTube video id from a watch/shorts/embed/youtu.be URL
function ytId(u) {
  const m = /^https?:\/\/(?:(?:www|m)\.)?(?:youtube(?:-nocookie)?\.com\/(?:watch\?(?:.*&)?v=|shorts\/|embed\/|live\/|v\/)|youtu\.be\/)([\w-]{11})/.exec(u || '');
  return m ? m[1] : '';
}
// "1:02:03", "62:03" or "3723" → seconds
function parseDur(v) {
  v = String(v ?? '').trim();
  if (/^\d+(\.\d+)?$/.test(v)) return Math.round(+v);
  const p = v.split(':').map(Number);
  return p.length > 1 && p.length < 4 && !p.some(isNaN) ? p.reduce((t, n) => t * 60 + n, 0) : 0;
}
const AUDIO_EXT = /\.(mp3|m4a|aac|ogg|oga|opus|wav|flac)(\?|$)/i;
const VIDEO_EXT = /\.(mp4|m4v|mov|m3u8)(\?|$)/i;
const isDirectVideo = (t, u) => /^video\/(mp4|quicktime|x-m4v)|mpegurl/.test(t) || (!/^(image|audio)/.test(t) && VIDEO_EXT.test(u));
// podcast episode or direct video feed enclosure (or media:content) and its length
function mediaAudio(el, base) {
  const cands = [...kids(el, 'enclosure'), ...kids(el, 'media:content'), ...kids(kid(el, 'media:group'), 'media:content')];
  let vid = null;
  for (const c of cands) {
    const raw = c.getAttribute('url') || c.getAttribute('href'), t = (c.getAttribute('type') || c.getAttribute('medium') || '').toLowerCase();
    const u = safeUrl(raw, base);
    if (!u) continue;
    if (/^audio/.test(t) || (!/^(image|video)/.test(t) && AUDIO_EXT.test(u)))
      return { audio: u, dur: parseDur(txt(el, 'itunes:duration')) || parseDur(c.getAttribute('duration')) };
    if (!vid && isDirectVideo(t, u))
      vid = { audio: u, mediaVideo: true, dur: parseDur(txt(el, 'itunes:duration')) || parseDur(c.getAttribute('duration')) };
  }
  return vid || {};
}
// plain text (YouTube/podcast descriptions) → paragraphs with clickable links
function textHtml(t) {
  t = (t || '').trim();
  if (!t) return '';
  return '<p>' + esc(t).replace(/https?:\/\/[^\s<]*[^\s<.,;:!?)\]]/g, u => `<a href="${u}">${u}</a>`).replace(/\n\s*\n+/g, '</p><p>').replace(/\n/g, '<br>\n') + '</p>';
}
function atomLink(el, base) {
  const ls = kids(el, 'link', 'atom:link');
  const l = ls.find(l => (!l.getAttribute('rel') || l.getAttribute('rel') === 'alternate') && (!l.getAttribute('type') || /html/.test(l.getAttribute('type')))) || ls.find(l => !l.getAttribute('rel'));
  return l ? safeUrl(l.getAttribute('href') || l.textContent.trim(), base) : '';
}
function atomHtml(el) {
  if (!el) return '';
  const type = el.getAttribute('type') || 'text';
  if (type === 'xhtml') return [...el.childNodes].map(n => n.nodeType === 1 ? new XMLSerializer().serializeToString(n) : esc(n.textContent)).join('');
  if (type === 'text') return esc(el.textContent.trim()).replace(/\n\n+/g, '</p><p>');
  return el.textContent;
}
function mediaImage(el, base) {
  const cands = [];
  const scan = e => {
    for (const c of e.children) {
      const n = c.nodeName.toLowerCase();
      if (n === 'media:group') scan(c);
      else if (n === 'media:thumbnail' && c.getAttribute('url')) cands.push(c.getAttribute('url'));
      else if (n === 'media:content' && c.getAttribute('url') && (/image/.test(c.getAttribute('medium') || c.getAttribute('type') || '') || /\.(jpe?g|png|webp|gif|avif)(\?|$)/i.test(c.getAttribute('url')))) cands.push(c.getAttribute('url'));
      else if (n === 'enclosure' && /^image/.test(c.getAttribute('type') || '') && c.getAttribute('url')) cands.push(c.getAttribute('url'));
      else if (n === 'itunes:image' && c.getAttribute('href')) cands.push(c.getAttribute('href'));
    }
  };
  scan(el);
  return cands[0] ? safeUrl(cands[0], base) : '';
}
function parseJsonFeed(j, base) {
  if (!j || !Array.isArray(j.items)) throw new Error('Not a valid feed');
  return {
    title: j.title || '', link: safeUrl(j.home_page_url || '', base),
    desc: j.description || '', author: (j.authors || [j.author]).filter(Boolean).map(a => a.name).join(', '),
    art: safeUrl(j.icon || j.favicon || '', base),
    items: j.items.map(i => {
      const link = safeUrl(i.url || i.external_url || '', base);
      const att = (i.attachments || []).find(x => /^audio/.test(x.mime_type || '') && safeUrl(x.url, base))
        || (i.attachments || []).find(x => safeUrl(x.url, base) && isDirectVideo((x.mime_type || '').toLowerCase(), x.url));
      const aurl = att ? safeUrl(att.url, base) : '';
      return {
        guid: String(i.id ?? i.url ?? ''), title: i.title || '', link,
        date: parseDate(i.date_published || i.date_modified), author: (i.authors || [i.author]).filter(Boolean).map(a => a.name).join(', '),
        html: i.content_html || (i.content_text ? '<p>' + esc(i.content_text) + '</p>' : i.summary ? esc(i.summary) : ''), image: safeUrl(i.image || i.banner_image || '', base),
        video: ytId(link),
        ...(aurl ? { audio: aurl, ...(isDirectVideo((att.mime_type || '').toLowerCase(), aurl) ? { mediaVideo: true } : {}), dur: Math.round(att.duration_in_seconds || 0) } : {}),
      };
    }),
  };
}

/* ---------- sanitizing ---------- */
const KEEP = new Set('a abbr b blockquote br caption cite code dd del details dfn div dl dt em figcaption figure h1 h2 h3 h4 h5 h6 hr i img ins kbd li mark ol p picture pre q s samp small source span strong sub summary sup table tbody td tfoot th thead time tr u ul video audio iframe'.split(' '));
const DROP = new Set('script style noscript noembed noframes xmp plaintext form input button select textarea object embed link meta base svg math template canvas head title nav frame frameset applet marquee portal fencedframe'.split(' '));
const ATTRS = { a: ['href', 'title'], img: ['src', 'srcset', 'alt', 'title', 'width', 'height'], source: ['src', 'srcset', 'type', 'media'], video: ['src', 'poster', 'width', 'height'], audio: ['src'], iframe: ['src'], td: ['colspan', 'rowspan'], th: ['colspan', 'rowspan'], time: ['datetime'], ol: ['start'] };
const TRACKER = /feedburner\.com\/~|feeds\.feedblitz|feedsportal|pixel\.|\/pixel|stats\.wordpress|doubleclick|\/~r\/|\/~ff\/|share-buttons|gravatar\.com\/avatar/i;
const EMBED = /^https:\/\/((www\.)?youtube(-nocookie)?\.com\/embed\/|player\.vimeo\.com\/video\/|w\.soundcloud\.com\/player\/|open\.spotify\.com\/embed\/|player\.twitch\.tv\/)/;

// saved: the stored full text of an article saved for offline reading (keepPictures), cleaned again (SANITIZE_V): its
// pictures point at the app's copies (feedme-img://p/<name>) with the web address in data-src, and both are kept.
// Anything from a feed, a page or another device is cleaned without it.
const SAVED_IMG = /^feedme-img:\/\/p\/[\w.-]+$/;
function sanitize(html, base, { saved = false } = {}) {
  const doc = new DOMParser().parseFromString(`<body>${html || ''}</body>`, 'text/html');
  const walk = node => {
    for (const c of [...node.childNodes]) if (c.nodeType === Node.COMMENT_NODE) c.remove(); // <!-- … --> isn't kept
    for (const el of [...node.children]) {
      const tag = el.localName;
      if (DROP.has(tag)) { el.remove(); continue; }
      walk(el);
      if (!KEEP.has(tag)) { el.replaceWith(...el.childNodes); continue; }
      const local = saved && tag === 'img' && SAVED_IMG.test(el.getAttribute('src') || '');
      if (tag === 'img' && !local) {
        const lazy = el.getAttribute('data-src') || el.getAttribute('data-lazy-src') || el.getAttribute('data-original');
        if (lazy) el.setAttribute('src', lazy);
        const ls = el.getAttribute('data-srcset') || el.getAttribute('data-lazy-srcset');
        if (ls) el.setAttribute('srcset', ls);
      }
      const allowed = ATTRS[tag] || [];
      for (const at of [...el.attributes]) if (!allowed.includes(at.name) && !(local && at.name === 'data-src')) el.removeAttribute(at.name);
      for (const at of local ? ['src', 'data-src'] : ['href', 'src', 'poster']) {
        if (!el.hasAttribute(at)) continue;
        const v = safeUrl(el.getAttribute(at), base, { mailto: at === 'href', localImg: local && at === 'src' });
        if (!v) el.removeAttribute(at); else el.setAttribute(at, v);
      }
      if (el.hasAttribute('srcset')) {
        const cleaned = mapSrcset(el.getAttribute('srcset'), u => safeUrl(u, base));
        if (cleaned) el.setAttribute('srcset', cleaned); else el.removeAttribute('srcset');
      }
      if (tag === 'a') { el.target = '_blank'; el.rel = 'noopener noreferrer'; }
      if (tag === 'img') {
        const w = +el.getAttribute('width'), h = +el.getAttribute('height'), src = el.getAttribute('src') || '';
        if (!src || (w && w <= 3) || (h && h <= 3) || TRACKER.test(src)) { el.remove(); continue; }
        el.setAttribute('loading', 'lazy'); el.setAttribute('decoding', 'async'); el.setAttribute('referrerpolicy', 'no-referrer');
      }
      if (tag === 'video' || tag === 'audio') { el.setAttribute('controls', ''); el.setAttribute('preload', 'none'); }
      if (tag === 'iframe') {
        let src = el.getAttribute('src') || '';
        if (!EMBED.test(src)) {
          if (src) { const a = doc.createElement('a'); a.href = src; a.textContent = 'Embedded content: ' + host(src); a.target = '_blank'; a.rel = 'noopener noreferrer'; el.replaceWith(a); } else el.remove();
          continue;
        }
        // Always normalize YouTube article embeds to https://www.youtube-nocookie.com/embed/
        if (/^https:\/\/(www\.)?youtube(-nocookie)?\.com\/embed\//.test(src)) {
          src = src.replace(/^https:\/\/(www\.)?youtube(-nocookie)?\.com\/embed\//, 'https://www.youtube-nocookie.com/embed/');
          el.setAttribute('src', src);
        }
        el.textContent = '';
        el.setAttribute('sandbox', 'allow-scripts allow-same-origin allow-presentation allow-popups');
        el.setAttribute('allowfullscreen', ''); el.setAttribute('loading', 'lazy');
        if (/youtube-nocookie\.com/.test(src)) el.setAttribute('referrerpolicy', 'strict-origin-when-cross-origin'); // YouTube refuses to play without one
      }
    }
  };
  walk(doc.body);
  // drop empty wrappers & "The post X appeared first on Y" boilerplate
  doc.body.querySelectorAll('p,div,span').forEach(e => { if (!e.textContent.trim() && !e.querySelector('img,video,iframe,audio,picture,br')) e.remove(); });
  doc.body.querySelectorAll('p').forEach(p => { if (/^The post .+ appeared first on .+\.?$/i.test(p.textContent.trim())) p.remove(); });
  const text = doc.body.textContent.replace(/\s+/g, ' ').trim();
  const img = doc.body.querySelector('img');
  return { html: doc.body.innerHTML.trim(), text, words: text ? text.split(' ').length : 0, image: img ? img.getAttribute('src') : '' };
}

/* ---------- duplicate articles ---------- */
// BBC's guids end in a page-section counter that changes as a story moves sections or is republished
// (…/news/articles/c804wxv7nl65o#1 → #2, #1 → #5), and its links carry ?at_medium=RSS&at_campaign=rss: keyed on the raw
// guid, each shift came in as a new article. Keys now strip fragments and known tracking parameters; identity query
// parameters (?p=123, ?id=…) stay. The same story in two subscribed feeds (BBC Top stories and UK) shows once.
const TRACK_PARAM = /^(utm_\w+|at_\w+|ns_\w+|wt\.\w+|ocid|cmpid|icid|xtor|mc_cid|mc_eid|fbclid|gclid|dclid|msclkid|igshid|smid|smtyp|_hsenc|_hsmi|mkt_tok|guccounter|ref_src)$/i;
// the address without tracking parameters; otherwise the string as it was (ids are hashes of it)
function stripTracking(u) {
  const h = u.indexOf('#'), base = h < 0 ? u : u.slice(0, h), q = base.indexOf('?');
  if (q < 0) return u;
  const name = p => { const k = p.split('=')[0]; try { return decodeURIComponent(k.replace(/\+/g, ' ')); } catch { return k; } };
  const parts = base.slice(q + 1).split('&'), kept = parts.filter(p => p && !TRACK_PARAM.test(name(p)));
  if (kept.length === parts.length) return u;
  return base.slice(0, q) + (kept.length ? '?' + kept.join('&') : '') + (h < 0 ? '' : u.slice(h));
}
// for comparing addresses: no scheme, www./m., tracking, trailing slash or fragment; bbc.com is bbc.co.uk
function canonUrl(u) {
  if (!/^https?:\/\//i.test(u || '')) return u || '';
  let x; try { x = new URL(stripTracking(u.trim())); } catch { return u; }
  const h = x.hostname.toLowerCase().replace(/^(www|m)\./, '').replace(/(^|\.)bbc\.com$/, '$1bbc.co.uk');
  return h + x.pathname.replace(/\/+$/, '') + x.search;
}
// what an item's id hashes: its guid (or link, or title + date) without tracking parameters or fragment
function itemKey(it) {
  const raw = it.guid || it.link || it.title + it.date;
  if (!/^https?:\/\//i.test(raw)) return raw;
  return stripTracking(raw.trim()).replace(/#.*$/, '');
}
// an article's address for matching copies: '' when it can't tell articles apart (none, or the site's front page)
function linkCanon(link, feed) {
  const c = /^https?:\/\//i.test(link || '') ? canonUrl(link) : '';
  if (!c || !/[/?]/.test(c)) return '';
  return feed?.siteUrl && c === canonUrl(feed.siteUrl) ? '' : c;
}
// the key copies of one story share, in any feed: its address (and enclosure, for episodes)
const dupMemo = new WeakMap(); // article → [link, audio, key]: lists ask for every row on each render
function dupKey(a) {
  const f = S.feedMap.get(a.feedId), su = f?.siteUrl || '';
  const m = dupMemo.get(a); if (m && m[0] === a.link && m[1] === a.audio && m[2] === su) return m[3];
  const l = linkCanon(a.link, f), k = l && (a.audio ? l + '|' + canonUrl(a.audio) : l);
  dupMemo.set(a, [a.link, a.audio, su, k]); return k;
}
const XD = { map: null, size: -1 };
const invalidateDups = () => { XD.map = null; invalidateFacts(); };
function dupIndex() {
  if (XD.map && XD.size === S.articles.size) return XD.map;
  const m = new Map();
  for (const a of S.articles.values()) { const k = dupKey(a); if (k) (m.get(k) || m.set(k, []).get(k)).push(a.id); }
  XD.map = m; XD.size = S.articles.size; return m;
}
// the other copies of an article (in other feeds)
const dupsOf = a => { const k = dupKey(a); return k ? (dupIndex().get(k) || []).map(id => S.articles.get(id)).filter(o => o && o !== a && o.feedId !== a.feedId) : []; };
// for the list builder (combined views): one row per story; the open one, else a starred one, else the first to arrive
function dropCrossDups(arr) {
  const ks = arr.map(dupKey), best = new Map();
  const rank = a => (a.id === S.selectedId ? 0 : 2) + (a.starred ? 0 : 1);
  const before = (a, b) => (rank(a) - rank(b) || (a.added || 0) - (b.added || 0) || (a.id < b.id ? -1 : 1)) < 0;
  arr.forEach((a, i) => { const k = ks[i]; if (k && (!best.has(k) || before(a, best.get(k)))) best.set(k, a); });
  for (let i = arr.length - 1; i >= 0; i--) { const b = ks[i] && best.get(ks[i]); if (b && b.feedId !== arr[i].feedId) arr.splice(i, 1); }
  return arr;
}
// for the unread counts: an unread copy in another subscribed feed arrived first (so All, Today and Folders count once)
const crossShadow = (a, pred) => dupsOf(a).some(o => !o.read && S.feedMap.has(o.feedId) && (!pred || pred(o)) && ((o.added || 0) - (a.added || 0) || (o.id < a.id ? -1 : 1)) < 0);
// reading (or unreading) one copy does the same to the others (from syncPairedState, which every read change calls)
function syncDupRead(a, read) {
  if (!a || read === undefined) return;
  for (const o of dupsOf(a)) if (!!o.read !== !!read) { o.read = !!read; markDirty(o); updateItem(o); }
}
// Once (MIGRATIONS): collapse duplicates already stored (same feed, same address). The oldest record stays and carries
// over read, starred (keeping HA star sync up to date), position, finished and full text from the others. Copies of a
// story in different feeds stay (each feed has its own), and share their read state.
function dedupeStored() {
  const groups = new Map(), puts = new Set(), dels = [];
  for (const a of S.articles.values()) {
    const k = dupKey(a); if (!k) continue;
    const g = a.feedId + ' ' + k; (groups.get(g) || groups.set(g, []).get(g)).push(a);
  }
  for (const g of groups.values()) {
    if (g.length < 2) continue;
    g.sort((a, b) => (a.added || 0) - (b.added || 0) || (a.date || 0) - (b.date || 0) || (a.id < b.id ? -1 : 1));
    const kept = [];
    for (const d of g) {
      // several entries on one page (a changelog) have different titles and days: those stay independent
      const keep = kept.find(k => d.title === k.title || Math.abs((d.date || 0) - (k.date || 0)) <= 36 * 36e5);
      if (!keep) { kept.push(d); continue; }
      if (d.read) keep.read = true;
      if (d.starred) {
        if (!keep.starred) { keep.starred = true; starChanged(keep); }
        starChanged({ id: d.id, starred: false }); // drop the deleted duplicate's star from HA sync
      }
      if (d.done && !keep.done) { keep.done = true; keep.pos = 0; }
      else if (!keep.done && (d.pos || 0) > (keep.pos || 0)) keep.pos = d.pos;
      if (d.full && !keep.full) { keep.full = d.full; keep.fullWords = d.fullWords; if (d.offline) keep.offline = true; }
      else if (d.offline && keep.full) keep.offline = true;
      keep.lastSeen = Math.max(keep.lastSeen || 0, d.lastSeen || 0);
      S.articles.delete(d.id); dels.push(d.id); puts.add(keep);
    }
  }
  invalidateDups();
  for (const ids of dupIndex().values()) {
    const as = ids.map(id => S.articles.get(id)).filter(Boolean);
    if (new Set(as.map(a => a.feedId)).size > 1 && as.some(a => a.read)) for (const a of as) if (!a.read) { a.read = true; puts.add(a); }
  }
  DB.write([...puts], dels);
}

/* ---------- feeds & articles ---------- */
function mergeItems(feed, items) {
  const now = Date.now(); let added = 0;
  // podcasts can carry years of episodes: only bring in recent ones (and always the latest three)
  const recent = now - S.settings.keepDays * 864e5;
  const newest = new Set(items.filter(i => i.audio).sort((a, b) => (b.date || 0) - (a.date || 0)).slice(0, 3));
  const xs = [], kn = new Map(), ln = new Map(), claimed = new Set();
  for (const it of items) {
    const raw = it.guid || it.link || it.title + it.date;
    if (!raw) continue;
    const key = itemKey(it), x = { it, raw, key, k: canonUrl(key), l: linkCanon(it.link, feed) };
    (kn.get(x.k) || kn.set(x.k, new Set()).get(x.k)).add(it.title || ''); if (x.l) (ln.get(x.l) || ln.set(x.l, new Set()).get(x.l)).add(it.title || '');
    xs.push(x);
  }
  // this feed's articles by key, and those stored before keys (or from a synced star) by address: built when needed
  let idx = null;
  const index = () => {
    if (idx) return idx; idx = { k: new Map(), l: new Map() };
    for (const a of S.articles.values()) {
      if (a.feedId !== feed.id) continue;
      if (a.k) idx.k.set(a.k, a);
      else if (a.k === undefined) { const l = linkCanon(a.link, feed); if (l) (idx.l.get(l) || idx.l.set(l, []).get(l)).push(a); }
    }
    return idx;
  };
  for (const x of xs) {
    const { it } = x;
    // entries in one fetch that differ only by what keys drop, under different titles, are different entries (one page's
    // #1, #2…): keyed as they come. The same story twice (BBC lists one in two sections, #1 and #9) is one article.
    const own = kn.get(x.k).size > 1;
    if (own) { x.key = x.raw; x.k = ''; }
    const id = feed.id + ':' + hash(x.key), rawId = feed.id + ':' + hash(x.raw);
    let ex = S.articles.get(id) || S.articles.get(rawId);
    if (!ex && !own) {
      const { k, l } = index(), c = k.get(x.k);
      if (c) ex = c;
      // stored before keys: the same address (one story in this fetch) and the same title or day; it keeps its id
      else if (x.l && ln.get(x.l).size === 1) ex = (l.get(x.l) || []).filter(a => !claimed.has(a.id) && (a.title === it.title || Math.abs((a.date || 0) - (it.date || now)) <= 36 * 36e5)).sort((a, b) => (a.added || 0) - (b.added || 0))[0];
    }
    let ch = false; // something to write
    if (ex && ex.k === undefined && x.k) { ex.k = x.k; idx?.k.set(x.k, ex); ch = true; } // found by its key from now on
    if (ex) {
      if (claimed.has(ex.id)) continue; // the same entry listed twice
      claimed.add(ex.id);
      // its date stays: a republished story doesn't move up the list (decision 0002)
      if (it.title && it.title !== ex.title) { ex.title = it.title; ch = true; }
      if (it.video && !ex.video) { ex.video = it.video; ch = true; }
      if (it.audio && it.audio !== ex.audio) { ex.audio = it.audio; invalidateDups(); ch = true; }
      if (it.mediaVideo && !ex.mediaVideo) { ex.mediaVideo = true; ch = true; }
      if (it.dur && !ex.dur) { ex.dur = it.dur; ch = true; }
      if (it.html && it.html !== ex.raw) { const s = sanitize(it.html, it.link || feed.url); ex.raw = it.html; ex.html = s.html; ex.text = s.text.slice(0, 400); ex.words = s.words; ch = true; }
      // still listed: lastSeen (what prune goes by) moves on when the article is written anyway, or once it's a day
      // old; not on every fetch, which rewrote every stored article each refresh (#48). prune allows for the day.
      if (ch || !(now - (ex.lastSeen || 0) < 864e5)) { ex.lastSeen = now; markDirty(ex); }
      continue;
    }
    if (it.audio && (it.date || now) < recent && !newest.has(it)) continue;
    if (isShort(it)) continue; // YouTube Shorts are never shown
    const s = sanitize(it.html, it.link || feed.url);
    const a = {
      id, feedId: feed.id, k: x.k, title: it.title || s.text.slice(0, 90) || '(untitled)', link: it.link, author: it.author || '',
      date: Math.min(it.date || now, now), raw: it.html || '', html: s.html, text: s.text.slice(0, 400), words: s.words,
      image: toHttps(it.image || s.image || ''), read: false, starred: false, added: now, lastSeen: now,
      video: it.video || '', audio: it.audio || '', ...(it.mediaVideo ? { mediaVideo: true } : {}), dur: it.dur || 0,
    };
    if (a.audio) applyMark(a);
    if (dupsOf(a).some(o => o.read)) a.read = true; // already read in another feed
    S.articles.set(id, a); claimed.add(id); markDirty(a); added++;
    if (XD.map) { if (XD.size === S.articles.size - 1) { const dk = dupKey(a); if (dk) (XD.map.get(dk) || XD.map.set(dk, []).get(dk)).push(id); XD.size = S.articles.size; } else invalidateDups(); }
    if (idx && x.k) idx.k.set(x.k, a);
  }
  if (added) invalidatePairs();
  return added;
}

/* ---------- outbound links & video embeds ---------- */
const TAG_A_RE = /<a\s+((?:"[^"]*"|'[^']*'|[^'">])*)>/gi;
const TAG_IFRAME_RE = /<iframe\s+((?:"[^"]*"|'[^']*'|[^'">])*)>/gi;
const ATTR_HREF_RE = /(?:^|\s)href\s*=\s*(?:"([^"]*)"|'([^']*)'|([^\s"'=<>`]+))/i;
const ATTR_SRC_RE = /(?:^|\s)src\s*=\s*(?:"([^"]*)"|'([^']*)'|([^\s"'=<>`]+))/i;
const decodeAttr = s => String(s || '')
  .replace(/&amp;/gi, '&')
  .replace(/&#0*38;/g, '&')
  .replace(/&quot;/gi, '"')
  .replace(/&#0*39;|&#x0*27;/gi, "'")
  .trim();
const isYtShortUrl = u => /youtube(?:-nocookie)?\.com\/shorts\//i.test(u || '');

const canonLinksStrCache = new Map();
function extractCanonLinks(html, base) {
  if (!html || typeof html !== 'string' || !/<a\s/i.test(html)) return [];
  const key = (base || '') + '\0' + html;
  const hit = canonLinksStrCache.get(key);
  if (hit) return hit;
  const out = new Set();
  TAG_A_RE.lastIndex = 0;
  let tm;
  while ((tm = TAG_A_RE.exec(html))) {
    const am = ATTR_HREF_RE.exec(tm[1]);
    if (!am) continue;
    const raw = decodeAttr(am[1] ?? am[2] ?? am[3]);
    if (!raw || raw[0] === '#' || /^mailto:/i.test(raw)) continue;
    const safe = safeUrl(raw, base);
    if (!safe) continue;
    const c = canonUrl(safe);
    if (c) out.add(c);
  }
  const res = [...out];
  if (canonLinksStrCache.size >= 400) canonLinksStrCache.delete(canonLinksStrCache.keys().next().value);
  canonLinksStrCache.set(key, res);
  return res;
}

const itemCanonLinksMemo = new WeakMap();
function itemCanonLinks(a) {
  if (!a || typeof a !== 'object') return [];
  const m = itemCanonLinksMemo.get(a);
  if (m && m[0] === a.html && m[1] === a.raw && m[2] === a.link) return m[3];
  const srcHtml = a.html || a.raw || '';
  const res = extractCanonLinks(srcHtml, a.link || undefined);
  itemCanonLinksMemo.set(a, [a.html, a.raw, a.link, res]);
  return res;
}

const itemEmbedVidsMemo = new WeakMap();
function itemEmbedVids(a) {
  if (!a || typeof a !== 'object') return { embeds: [], links: [] };
  const m = itemEmbedVidsMemo.get(a);
  if (m && m[0] === a.html && m[1] === a.raw && m[2] === a.link) return m[3];
  const embeds = new Set();
  const links = new Set();
  const srcHtml = a.html || a.raw || '';
  const base = a.link || undefined;
  if (srcHtml && /<iframe\s/i.test(srcHtml)) {
    TAG_IFRAME_RE.lastIndex = 0;
    let tm;
    while ((tm = TAG_IFRAME_RE.exec(srcHtml))) {
      const am = ATTR_SRC_RE.exec(tm[1]);
      if (!am) continue;
      const raw = decodeAttr(am[1] ?? am[2] ?? am[3]);
      if (!raw) continue;
      const safe = safeUrl(raw, base);
      if (!safe || isYtShortUrl(safe)) continue;
      const vid = ytValid(ytId(safe));
      if (vid) embeds.add(vid);
    }
  }
  if (!a.video && !a.virtVideo && a.link && !isShort(a) && !isYtShortUrl(a.link)) {
    const lid = ytValid(ytId(a.link));
    if (lid) embeds.add(lid);
  }
  if (srcHtml && /<a\s/i.test(srcHtml)) {
    TAG_A_RE.lastIndex = 0;
    let tm;
    while ((tm = TAG_A_RE.exec(srcHtml))) {
      const am = ATTR_HREF_RE.exec(tm[1]);
      if (!am) continue;
      const raw = decodeAttr(am[1] ?? am[2] ?? am[3]);
      if (!raw || raw[0] === '#' || /^mailto:/i.test(raw)) continue;
      const safe = safeUrl(raw, base);
      if (!safe || isYtShortUrl(safe)) continue;
      const vid = ytValid(ytId(safe));
      if (vid && !embeds.has(vid)) links.add(vid);
    }
  }
  const res = { embeds: [...embeds], links: [...links] };
  itemEmbedVidsMemo.set(a, [a.html, a.raw, a.link, res]);
  return res;
}


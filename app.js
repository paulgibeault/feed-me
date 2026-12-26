'use strict';

const DEFAULTS = {
  theme: 'auto', readerFont: 'serif', fontSize: 19, width: 'normal',
  filter: 'unread', sort: 'newest', groupBy: 'day', layout: 'compact', mode: 'articles', markOnOpen: true, refreshMins: 30, keepDays: 30,
  collapsed: {}, view: { type: 'all' },
  menuPos: 'tl', // the ☰ button: top left, or a floating button bottom right (narrow screens)
  // the iPhone app only: auto-downloads and articles saved for offline reading
  dlAuto: 2, dlWifi: true, dlKeepDays: 14, dlMaxGB: 5, offlineDays: 3,
  // YouTube playback & Pocket Handoff for paired video/podcast shows
  ytPlaysInline: 1, pocketHandoff: true, autoResumeVideo: true,
  autoplayNext: true, airpodsNext: false, showSpeeds: {},
  shareAlert: true, // an article sent to someone at home also alerts their phone (Home Assistant notification)
  syncWarnH: 24, // a quiet line under the feeds once the last sync that reached Home Assistant is older than this (0: never)
  epPairs: {}, epOffsets: {}, feedOffsets: {}, pairDismissed: [],
};

/* ---------- errors ---------- */
// If startup fails, a screen that says so, with a Reload button (not a blank page)
function showFatal(e) {
  console.error('Feed Me could not start', e);
  try { doctorNote('fatal', String(e?.stack || e)); } catch {}
  if ($('#fatal')) return;
  const d = document.createElement('div');
  d.id = 'fatal'; d.setAttribute('role', 'alert');
  d.innerHTML = `<div class="big">⚠️</div><b>Feed Me couldn't start</b>`
    + `<p>Something went wrong while loading. Your feeds and articles are still saved on this device.</p>`
    + `<code>${esc(e?.message || e || 'Unknown error')}</code><button class="btn primary" type="button">Reload</button>`;
  d.querySelector('button').addEventListener('click', () => location.reload());
  document.body.append(d);
}
// A promise that failed with nobody to catch it: say so, with a Reload button (at most once every 30 s). The page
// still works, so a toast, not the full screen. Media play() interruptions are routine.
let rejectedAt = 0;
addEventListener('unhandledrejection', ev => {
  const e = ev.reason;
  if (e?.name === 'AbortError' || e?.name === 'NotAllowedError') return;
  console.error('Unhandled rejection', e);
  try { doctorNote('rejection', String(e?.stack || e)); } catch {}
  let ready = false; try { ready = S.ready; } catch {}
  if (!ready || Date.now() - rejectedAt < 30e3) return; // during startup, init()'s own catch shows the error screen
  rejectedAt = Date.now();
  toast(`Something went wrong: ${e?.message || e}`, 'Reload', () => location.reload());
});

const ICONS = {
  menu: '<path d="M4 6h16M4 12h16M4 18h16"/>',
  refresh: '<path d="M21 12a9 9 0 1 1-2.64-6.36L21 8"/><path d="M21 3v5h-5"/>',
  checks: '<path d="M18 6 7 17l-5-5"/><path d="m22 10-7.5 7.5L13 16"/>',
  star: '<path d="M12 2.5l2.9 6 6.6.9-4.8 4.6 1.2 6.5L12 17.4l-5.9 3.1 1.2-6.5L2.5 9.4l6.6-.9z"/>',
  external: '<path d="M15 3h6v6"/><path d="M10 14 21 3"/><path d="M18 13v6a2 2 0 0 1-2 2H5a2 2 0 0 1-2-2V8a2 2 0 0 1 2-2h6"/>',
  back: '<path d="m15 18-6-6 6-6"/>',
  up: '<path d="m18 15-6-6-6 6"/>',
  down: '<path d="m6 9 6 6 6-6"/>',
  chev: '<path d="m9 18 6-6-6-6"/>',
  share: '<path d="M4 12v8a2 2 0 0 0 2 2h12a2 2 0 0 0 2-2v-8"/><path d="m16 6-4-4-4 4"/><path d="M12 2v13"/>',
  dot: '<circle cx="12" cy="12" r="5"/>',
  sliders: '<path d="M4 21v-7M4 10V3M12 21v-9M12 8V3M20 21v-5M20 12V3M1 14h6M9 8h6M17 16h6"/>',
  plus: '<path d="M12 5v14M5 12h14"/>',
  list: '<path d="M8 6h13M8 12h13M8 18h13M3 6h.01M3 12h.01M3 18h.01"/>',
  inbox: '<path d="M22 12h-6l-2 3h-4l-2-3H2"/><path d="M5.45 5.11 2 12v6a2 2 0 0 0 2 2h16a2 2 0 0 0 2-2v-6l-3.45-6.89A2 2 0 0 0 16.76 4H7.24a2 2 0 0 0-1.79 1.11z"/>',
  sun: '<circle cx="12" cy="12" r="4"/><path d="M12 2v2M12 20v2M4.93 4.93l1.41 1.41M17.66 17.66l1.41 1.41M2 12h2M20 12h2M6.34 17.66l-1.41 1.41M19.07 4.93l-1.41 1.41"/>',
  doc: '<path d="M14 2H6a2 2 0 0 0-2 2v16a2 2 0 0 0 2 2h12a2 2 0 0 0 2-2V8z"/><path d="M14 2v6h6M16 13H8M16 17H8M10 9H8"/>',
  search: '<circle cx="11" cy="11" r="7"/><path d="m21 21-4.3-4.3"/>',
  x: '<path d="M18 6 6 18M6 6l12 12"/>',
  upload: '<path d="M21 15v4a2 2 0 0 1-2 2H5a2 2 0 0 1-2-2v-4"/><path d="m17 8-5-5-5 5M12 3v12"/>',
  download: '<path d="M21 15v4a2 2 0 0 1-2 2H5a2 2 0 0 1-2-2v-4"/><path d="m7 10 5 5 5-5M12 15V3"/>',
  grid: '<rect x="3" y="3" width="7" height="7" rx="1.5"/><rect x="14" y="3" width="7" height="7" rx="1.5"/><rect x="3" y="14" width="7" height="7" rx="1.5"/><rect x="14" y="14" width="7" height="7" rx="1.5"/>',
  edit: '<path d="M12 20h9"/><path d="M16.5 3.5a2.12 2.12 0 0 1 3 3L7 19l-4 1 1-4z"/>',
  folder: '<path d="M3 7a2 2 0 0 1 2-2h4l2 2h8a2 2 0 0 1 2 2v8a2 2 0 0 1-2 2H5a2 2 0 0 1-2-2z"/>',
  check: '<path d="M20 6 9 17l-5-5"/>',
  play: '<path d="M7 4.5v15l12.5-7.5z"/>',
  tv: '<rect x="2.5" y="4.5" width="19" height="13" rx="2"/><path d="M8 21h8M12 17.5V21"/>',
  next: '<path d="M5 4.5v15l11-7.5z"/><rect x="17" y="4.5" width="2.5" height="15" rx="1"/>',
  pause: '<rect x="6" y="4.5" width="4" height="15" rx="1"/><rect x="14" y="4.5" width="4" height="15" rx="1"/>',
  headphones: '<path d="M3 18v-6a9 9 0 0 1 18 0v6"/><path d="M21 19a2 2 0 0 1-2 2h-1a2 2 0 0 1-2-2v-3a2 2 0 0 1 2-2h3zM3 19a2 2 0 0 0 2 2h1a2 2 0 0 0 2-2v-3a2 2 0 0 0-2-2H3z"/>',
  rew: '<path d="M3 12a9 9 0 1 0 2.64-6.36L3 8"/><path d="M3 3v5h5"/>',
  fwd: '<path d="M21 12a9 9 0 1 1-2.64-6.36L21 8"/><path d="M21 3v5h-5"/>',
  moon: '<path d="M21 12.8A9 9 0 1 1 11.2 3a7 7 0 0 0 9.8 9.8z"/>',
  skipad: '<path d="M4 5v14l9-7z"/><path d="M13 5v14l9-7z"/>',
  link: '<path d="M10 13a5 5 0 0 0 7.54.54l3-3a5 5 0 0 0-7.07-7.07l-1.72 1.71"/><path d="M14 11a5 5 0 0 0-7.54-.54l-3 3a5 5 0 0 0 7.07 7.07l1.71-1.71"/>',
  pulse: '<path d="M22 12h-4l-3 9L9 3l-3 9H2"/>',
  trash: '<path d="M3 6h18M8 6V4a2 2 0 0 1 2-2h4a2 2 0 0 1 2 2v2M19 6l-1 14a2 2 0 0 1-2 2H8a2 2 0 0 1-2-2L5 6"/>',
  gear: '<circle cx="12" cy="12" r="3"/><path d="M19.4 15a1.65 1.65 0 0 0 .33 1.82l.06.06a2 2 0 1 1-2.83 2.83l-.06-.06a1.65 1.65 0 0 0-1.82-.33 1.65 1.65 0 0 0-1 1.51V21a2 2 0 1 1-4 0v-.09A1.65 1.65 0 0 0 9 19.4a1.65 1.65 0 0 0-1.82.33l-.06.06a2 2 0 1 1-2.83-2.83l.06-.06a1.65 1.65 0 0 0 .33-1.82 1.65 1.65 0 0 0-1.51-1H3a2 2 0 1 1 0-4h.09A1.65 1.65 0 0 0 4.6 9a1.65 1.65 0 0 0-.33-1.82l-.06-.06a2 2 0 1 1 2.83-2.83l.06.06a1.65 1.65 0 0 0 1.82.33H9a1.65 1.65 0 0 0 1-1.51V3a2 2 0 1 1 4 0v.09a1.65 1.65 0 0 0 1 1.51 1.65 1.65 0 0 0 1.82-.33l.06-.06a2 2 0 1 1 2.83 2.83l-.06.06a1.65 1.65 0 0 0-.33 1.82V9a1.65 1.65 0 0 0 1.51 1H21a2 2 0 1 1 0 4h-.09a1.65 1.65 0 0 0-1.51 1z"/>',
  copy: '<rect x="9" y="9" width="12" height="12" rx="2"/><path d="M5 15H4a2 2 0 0 1-2-2V4a2 2 0 0 1 2-2h9a2 2 0 0 1 2 2v1"/>',
  paste: '<rect x="8" y="2" width="8" height="4" rx="1"/><path d="M16 4h2a2 2 0 0 1 2 2v14a2 2 0 0 1-2 2H6a2 2 0 0 1-2-2V6a2 2 0 0 1 2-2h2"/>',
  alert: '<path d="M10.3 3.9 1.8 18a2 2 0 0 0 1.7 3h17a2 2 0 0 0 1.7-3L13.7 3.9a2 2 0 0 0-3.4 0z"/><path d="M12 9v4M12 17h.01"/>',
  more: '<circle cx="5" cy="12" r="1.6" fill="currentColor" stroke="none"/><circle cx="12" cy="12" r="1.6" fill="currentColor" stroke="none"/><circle cx="19" cy="12" r="1.6" fill="currentColor" stroke="none"/>',
  pin: '<path d="M9 4h6l-1 5 3 4H7l3-4z"/><path d="M12 13v9"/>',
};
const ic = (n, c = '') => `<svg class="ic ${c}" viewBox="0 0 24 24" aria-hidden="true">${ICONS[n] || ''}</svg>`;

function favicon(feed, cls = 'fav') {
  if (feed?.home) return '<span class="fav-l home" aria-hidden="true">🏠</span>';
  const h = host(feed?.siteUrl || feed?.url || '');
  const letter = esc((feed?.title || h || '?').trim()[0] || '?');
  if (!h) return `<span class="fav-l" aria-hidden="true">${letter}</span>`;
  if (nativeHas('icons')) {
    const u = siteIcon(h, feed);
    return u ? `<img class="${cls}" data-l="${letter}" data-fh="${esc(h)}" src="${esc(u)}" alt="">` : `<span class="fav-l" aria-hidden="true" data-fh="${esc(h)}">${letter}</span>`;
  }
  return `<span class="fav-l" aria-hidden="true">${letter}</span>`;
}
// A feed's icon comes from the publisher's own site, not a third party: its apple-touch-icon or
// <link rel=icon>, else /favicon.ico. It's looked up once per site (three at a time, after the list has drawn), and
// the app keeps a small copy (icon.save), so lists only read feedme.icons; until then, and for sites with no icon, the
// letter shows. "No icon" is remembered only when the site answered (asked again after a week); a network failure is
// tried again later. A found icon is fetched afresh after a month. YouTube channels keep the letter: the app reads
// youtube.com only for the feed of a channel that's pasted.
let iconMap = null;
const iconWant = new Map(), iconAsked = new Set(), iconFails = new Map();
let iconBusy = 0;
const iconCache = () => iconMap ||= lsGet('feedme.icons', {});
const noIconHost = h => /(^|\.)(youtube\.com|youtu\.be)$/.test(h);
function siteIcon(h, feed) {
  if (noIconHost(h)) return '';
  const e = iconCache()[h], age = e ? Date.now() - e.at : Infinity;
  if ((e?.u ? age > 30 * 864e5 : age > 7 * 864e5) && !iconAsked.has(h) && !iconWant.has(h)) { iconWant.set(h, feed); setTimeout(iconPump, 300); }
  return e?.u || '';
}
function iconPump() {
  while (iconBusy < 3 && iconWant.size) {
    const [h, feed] = iconWant.entries().next().value;
    const old = iconCache()[h]?.u || '';
    iconWant.delete(h); iconAsked.add(h); iconBusy++;
    findIcon(h, feed, !!old).catch(() => ({ u: '', answered: false })).then(({ u, answered }) => {
      iconBusy--;
      if (u || answered) { iconCache()[h] = { u: u || old, at: Date.now() }; lsSet('feedme.icons', iconMap); }
      // offline or timed out: not remembered; tried again in a while, at most twice more this session (a site the app
      // can never reach, such as one with no https, would otherwise be asked every 10 minutes)
      else { const n = (iconFails.get(h) || 0) + 1; iconFails.set(h, n); if (n < 3) setTimeout(() => iconAsked.delete(h), 10 * 60e3); }
      if (u && !old) for (const el of $$(`.fav-l[data-fh="${CSS.escape(h)}"]`)) el.outerHTML = `<img class="fav" data-l="${esc(el.textContent)}" data-fh="${esc(h)}" src="${esc(u)}" alt="">`;
      iconPump();
    });
  }
}
// → { u: the saved icon's address or '', answered: whether the site answered at all }; `fresh` fetches it again
async function findIcon(h, feed, fresh) {
  const site = /^https?:/i.test(feed?.siteUrl || '') ? new URL(feed.siteUrl).origin : 'https://' + h;
  const found = [];
  let answered = false;
  try {
    const r = await native.call('fetch', { url: site + '/', timeout: 10 }, { timeout: 15e3 });
    answered = true;
    if (r.status < 400) {
      const head = r.text.match(/<head[\s>][\s\S]*?<\/head>/i)?.[0] || r.text.slice(0, 100000);
      const links = $$('link[rel][href]', new DOMParser().parseFromString(head, 'text/html')).map(l => ({
        rel: l.getAttribute('rel').toLowerCase().split(/\s+/), href: absUrl(l.getAttribute('href'), r.url),
        size: Math.max(0, ...(l.getAttribute('sizes') || '').split(/\s+/).map(s => parseInt(s) || 0)) }));
      // apple-touch-icon first (square, made for small sizes), then the biggest plain icon; no SVG (the app can't shrink it)
      const pick = k => links.filter(l => l.rel.includes(k) && /^https?:/i.test(l.href) && !/\.svg(\?|$)/i.test(l.href)).sort((a, b) => b.size - a.size).map(l => l.href);
      found.push(...pick('apple-touch-icon'), ...pick('apple-touch-icon-precomposed'), ...pick('icon'));
    }
  } catch {}
  if (!answered) return { u: '', answered };
  found.push(site + '/favicon.ico');
  for (const url of [...new Set(found)].slice(0, 4)) { try { return { u: await native.call('icon.save', { url, fresh }, { timeout: 20e3 }), answered }; } catch {} }
  return { u: '', answered };
}
// a date for datetime="": '' for one that isn't a date (toISOString throws on those, which broke the whole list)
const isoDate = t => { const d = new Date(t); return isNaN(d) ? '' : d.toISOString(); };
// a date from elsewhere (a synced star): a time in ms, or 0
const validTime = t => { const n = typeof t === 'number' ? t : typeof t === 'string' ? (/^\d+$/.test(t) ? +t : Date.parse(t)) : NaN; return Number.isFinite(n) && n > 0 && n < 8.64e15 ? n : 0; };
function ago(t) {
  const s = (Date.now() - t) / 1000;
  if (s < 60) return 'now';
  if (s < 3600) return Math.floor(s / 60) + 'm';
  if (s < 86400) return Math.floor(s / 3600) + 'h';
  if (s < 604800) return Math.floor(s / 86400) + 'd';
  return new Date(t).toLocaleDateString(undefined, { month: 'short', day: 'numeric' });
}
function agoSpoken(t) {
  const s = (Date.now() - t) / 1000, n = (v, u) => `${v} ${u}${v === 1 ? '' : 's'} ago`;
  if (s < 60) return 'just now';
  if (s < 3600) return n(Math.floor(s / 60), 'minute');
  if (s < 86400) return n(Math.floor(s / 3600), 'hour');
  if (s < 604800) return n(Math.floor(s / 86400), 'day');
  return new Date(t).toLocaleDateString(undefined, { month: 'long', day: 'numeric' });
}
// spoken by VoiceOver only (.sr): "12" next to a feed is 12 unread
const srText = t => `<span class="sr">${t}</span>`;
function dayLabel(t) {
  const d = new Date(t); d.setHours(0, 0, 0, 0);
  const today = new Date(); today.setHours(0, 0, 0, 0);
  const diff = Math.round((today - d) / 864e5);
  if (diff <= 0) return 'Today';
  if (diff === 1) return 'Yesterday';
  if (diff < 7) return d.toLocaleDateString(undefined, { weekday: 'long' });
  return d.toLocaleDateString(undefined, { month: 'long', day: 'numeric', year: d.getFullYear() !== today.getFullYear() ? 'numeric' : undefined });
}
const shortDate = t => { const d = new Date(t); return d.toLocaleString(undefined, { month: 'short', day: 'numeric', year: d.getFullYear() !== new Date().getFullYear() ? 'numeric' : undefined, hour: 'numeric', minute: '2-digit' }); };
const fullDate = t => new Date(t).toLocaleString(undefined, { weekday: 'short', month: 'short', day: 'numeric', year: 'numeric', hour: 'numeric', minute: '2-digit' });

let toastTimer, announceTimer;
// a message for VoiceOver (an empty region first, so the same message twice is spoken twice)
function announce(msg) {
  if (nativeHas('announce')) return void native.call('announce', { text: msg }).catch(() => {}); // the app: iOS speaks it
  const r = $('#announce'); if (!r) return;
  r.textContent = ''; clearTimeout(announceTimer); announceTimer = setTimeout(() => { r.textContent = msg; }, 60);
}
// The toast goes in the sheet on top, if one's open: outside it, the toast would be under the top layer, and the page
// behind a modal sheet is inert, so its Undo couldn't be tapped (Unsubscribe or Move in Manage feeds, for one). When
// that sheet closes it moves on to the next one, or back to the page.
function toastHome(t = $('#toast'), gone = null) {
  const open = $$('dialog[open]').filter(d => d !== gone);
  const home = document.activeElement?.closest('dialog[open]');
  const to = home && home !== gone ? home : open.pop() || document.body;
  if (t.parentElement !== to) to.append(t);
}
document.addEventListener('close', e => { const t = $('#toast'); if (t && e.target.contains?.(t)) toastHome(t, e.target); }, true);
function toast(msg, action, fn) {
  const t = $('#toast');
  toastHome(t);
  t.innerHTML = `<span>${esc(msg)}</span>` + (action ? `<button>${esc(action)}</button>` : '');
  announce(action ? `${msg}. ${action} is at the bottom of the screen.` : msg);
  if (action) t.querySelector('button').onclick = () => { t.classList.remove('show'); fn(); };
  t.classList.add('show');
  clearTimeout(toastTimer);
  toastTimer = setTimeout(() => t.classList.remove('show'), action ? 6000 : 3200);
}

/* ---------- storage ---------- */
// localStorage writes can throw (the quota is full, or storage is off): none may stop what called them (a refresh
// that never ends, a blank page at launch). Says so once.
let lsWarned = false;
function lsPut(k, s) {
  try { localStorage.setItem(k, s); return true; }
  catch (e) {
    console.warn('localStorage', k, e);
    if (!lsWarned) { lsWarned = true; setTimeout(() => toast("Couldn't save your settings: this device's storage may be full")); }
    return false;
  }
}
const lsSet = (k, v) => lsPut(k, JSON.stringify(v));
// Articles live in IndexedDB. Without it (it failed to open) the app runs from memory and says so once.
const DB = {
  // lost: WebKit closed the connection (it can, after the app has been in the background); the next flush reopens it
  db: null, mem: new Map(), failed: false, fails: 0, dels: new Set(), lost: false, reopening: null,
  open() {
    return new Promise(res => {
      const no = () => { this.failed = true; res(); };
      try {
        const r = indexedDB.open('feedme', 1);
        r.onupgradeneeded = () => r.result.createObjectStore('articles', { keyPath: 'id' });
        r.onsuccess = () => { this.db = r.result; this.failed = false; this.db.onclose = () => { this.lost = true; }; res(); };
        r.onerror = no; r.onblocked = no;
      } catch { no(); }
    });
  },
  all() {
    if (!this.db) return Promise.resolve([]);
    return new Promise(res => {
      const q = this.db.transaction('articles').objectStore('articles').getAll();
      q.onsuccess = () => res(q.result || []); q.onerror = () => res([]);
    });
  },
  // Resolves true once the transaction commits. If it fails or aborts, its articles go back into S.dirty (and its
  // deletions into DB.dels) for the next flush, which waits longer after each failure in a row.
  write(puts, dels) {
    if (!this.db || (!puts.length && !dels.length)) return Promise.resolve(!!this.db);
    return new Promise(res => {
      const failed = e => {
        if (failed.done) return; failed.done = true;
        console.warn('IndexedDB write failed', e);
        if (/InvalidStateError|UnknownError/.test(e?.name) || /connection|closing|closed/i.test(e?.message)) this.lost = true;
        puts.forEach(a => { if (S.articles.has(a.id)) S.dirty.add(a.id); });
        dels.forEach(id => { if (!S.articles.has(id)) this.dels.add(id); });
        this.fails++; flushLater();
        res(false);
      };
      let tx;
      try {
        tx = this.db.transaction('articles', 'readwrite');
        const st = tx.objectStore('articles');
        puts.forEach(a => st.put(a)); dels.forEach(id => st.delete(id));
      } catch (e) { try { tx?.abort(); } catch {} return failed(e); }
      tx.oncomplete = () => { this.fails = 0; res(true); };
      tx.onerror = () => failed(tx.error); tx.onabort = () => failed(tx.error);
    });
  },
  // a new connection in place of a lost one: true if it opened
  reopen() {
    return this.reopening ||= (async () => {
      this.lost = false;
      try { this.db?.close(); } catch {}
      this.db = null;
      await this.open();
      if (!this.db) this.lost = true;
      this.reopening = null;
      return !!this.db;
    })();
  },
  backoff() { return Math.min(60e3, 1000 * 2 ** Math.min(this.fails - 1, 6)); },
  clear() { if (this.db) this.db.transaction('articles', 'readwrite').objectStore('articles').clear(); },
};

const S = {
  feeds: [], feedMap: new Map(), articles: new Map(), settings: {},
  view: { type: 'all' }, mode: 'articles', audioFilter: 'all', videoFilter: 'all', hubShow: '',
  selectedId: null, list: [], listLimit: 200, query: '', showKind: 'all',
  sticky: new Set(), dirty: new Set(), collapsedGroups: new Set(), groups: new Map(), refreshing: false, lastRefresh: 0,
};

function loadSettings() {
  try { S.settings = { ...DEFAULTS, ...JSON.parse(localStorage.getItem('feedme.settings') || '{}') }; }
  catch { S.settings = { ...DEFAULTS }; }
  if (!isObj(S.settings.showSpeeds)) S.settings.showSpeeds = {};
  S.mode = validMode(S.settings.mode);
  S.view = S.settings.view || { type: 'all' };
  if (['audio', 'podcasts', 'video', 'articles'].includes(S.view.type)) {
    S.mode = S.settings.mode = S.view.type === 'podcasts' ? 'audio' : S.view.type;
    S.view = { type: 'all' };
  }
}
function saveSettings() { S.settings.view = S.view; lsSet('feedme.settings', S.settings); }
function saveFeeds() {
  trackFeeds();
  // a list with feeds in it is a choice made (init: the first-launch topics); a feed added from Add instead of the
  // topics ends the pick too
  // (not while the topics are on screen: a feed added meanwhile, from Siri or the share sheet, joins what they pick)
  if (S.feeds.length) { lsPut('feedme.picked', '1'); if (AC.welcome?.topics && !$('#dlg-welcome').open) AC.welcome = null; }
  lsSet('feedme.feeds', S.feeds);
  buildFeedMap(); invalidatePairs();
}
// The built-in Home feed is in the map (so it shows, counts and filters like any feed) but never in S.feeds, so it
// isn't synced, exported, offered as a starter feed, or removable.
function buildFeedMap() { S.feedMap = new Map([...(homeOn() ? [HOME] : []), ...(S.feeds || [])].map(f => [f.id, f])); }
let flushTimer;
// after a failed write the next try waits 1 s, 2 s, 4 s… up to a minute
function flushLater() { clearTimeout(flushTimer); flushTimer = setTimeout(flush, DB.fails ? DB.backoff() : 400); }
// Caches over the articles, dropped whenever one is written (markDirty), the dup index is dropped (articles came or
// went), or pairing is (feeds changed): FF, each feed's media facts (feedMedia); CM, counts() within one render (inFrame).
const FF = { map: null, size: -1 }, CM = { depth: 0, c: null };
const invalidateFacts = () => { FF.map = null; CM.c = null; LINKS.dirty = true; };
function markDirty(a) { S.dirty.add(a.id); invalidateFacts(); flushLater(); }
function flush() {
  clearTimeout(flushTimer);
  // reopen first; the changes stay in S.dirty until then (and through a reopen that fails: tried again later)
  if (DB.lost) return DB.reopen().then(ok => ok ? flush() : (DB.fails++, flushLater(), false));
  const puts = [...S.dirty].map(id => S.articles.get(id)).filter(Boolean);
  const dels = [...DB.dels].filter(id => !S.articles.has(id));
  S.dirty.clear(); DB.dels.clear();
  return DB.write(puts, dels);
}
addEventListener('pagehide', () => { flush(); savePlace(); }); // leaving the screen: onVisibility

/* ---------- networking ---------- */
// Inside the Feed Me iPhone app the app fetches directly via NativeFetch (no CORS, no proxies).
const APP_FETCH = !!window.native?.caps?.includes('fetch');
async function appFetch(url) {
  // the app's timeout only counts idle time: a server that trickles bytes mustn't hold up the other routes
  const r = await native.call('fetch', { url, timeout: 20 }, { timeout: 25e3 });
  return { ok: r.status >= 200 && r.status < 300, status: r.status, headers: new Headers(), text: async () => r.text };
}
// The app allows no plain http to the internet (App Transport Security; ios/README.md): in the app, http addresses
// are asked for over https, which nearly every site serves too. Local-network names (dev servers) are left alone,
// as the app's own HTTPS.swift does. Outside the app these return what they're given.
// Only the https-only app build (it also has the 'auth' capability); older app builds that load the HA-served page
// still allow http, and must keep storing the addresses that worked.
const APP_HTTPS = !!window.native?.caps?.includes('auth');
// Genuine local-network / loopback / private addresses only (never public IP literals).
const LOCAL_HOST = /^(localhost|[^.:\[\]]+|.*\.local|0\.0\.0\.0|127\.\d+\.\d+\.\d+|10\.\d+\.\d+\.\d+|192\.168\.\d+\.\d+|172\.(1[6-9]|2\d|3[01])\.\d+\.\d+|169\.254\.\d+\.\d+|\[(::|::1|::ffff:.*|f[cd][0-9a-f]{2}:.*|fe[89ab][0-9a-f]:.*)\])$/i;
function isPublicWebUrl(u) {
  const s = safeUrl(u); if (!s) return false;
  try { const x = new URL(s); return !LOCAL_HOST.test(x.hostname) && !/\.(local|lan|internal|intranet|home|arpa|localhost|localdomain|hassio|corp|hass\.io)$/i.test(x.hostname); } catch { return false; }
}
function toHttps(u) {
  if (!APP_HTTPS || !/^http:\/\//i.test(u || '')) return u;
  try { const x = new URL(u); if (LOCAL_HOST.test(x.hostname)) return u; x.protocol = 'https:'; if (x.port === '80') x.port = ''; return x.href; } catch { return u; }
}
// the picture and media addresses in an article's (sanitized) HTML, upgraded on the DOM
function httpsHtml(h) {
  if (!APP_HTTPS || !h || !/http:\/\//i.test(h)) return h;
  const doc = new DOMParser().parseFromString(`<body>${h}</body>`, 'text/html');
  for (const el of doc.body.querySelectorAll('img,source,video,audio')) {
    for (const at of ['src', 'poster', 'data-src']) {
      const v = el.getAttribute(at);
      if (v && /^http:\/\//i.test(v)) el.setAttribute(at, toHttps(v));
    }
    if (el.hasAttribute('srcset')) {
      el.setAttribute('srcset', mapSrcset(el.getAttribute('srcset'), toHttps));
    }
  }
  return doc.body.innerHTML;
}
// Episode downloads, in the app only. Keyed by article id (some feeds give an episode a new signed URL on every
// refresh); DL: id → { state: 'progress' | 'done', p }. The app keeps the files.
const APP_DL = !!window.native?.caps?.includes('download');
const APP_IMAGES = !!window.native?.caps?.includes('images');
const DL = new Map();
let dlReady = false, NET = {};
// an episode's address as the app's player knows it
const epUrl = u => { try { return new URL(u, location.href).href; } catch { return u; } };
function dlInit() {
  if (!APP_DL) return;
  window.native.on('download', x => {
    if (x.state === 'progress' || x.state === 'done') DL.set(x.key, x); else DL.delete(x.key);
    if (x.state === 'error') { dlSkipAdd(x.key); if (x.key === S.selectedId) toast(/only works over http/.test(x.error) ? x.error : "Couldn't download this episode"); } // no retry loop; Download still works
    updateEpisodeUI(); updateVideoUI();
  });
  const keys = [...S.articles.values()].filter(a => a.audio).map(a => a.id);
  native.call('download.list', { keys }).then(list => {
    for (const x of list) DL.set(x.key, x);
    dlReady = true; updateEpisodeUI(); syncNativeAudioQueue(); setTimeout(curate, 3000);
  }).catch(() => { dlReady = true; syncNativeAudioQueue(); });
  $('#s-offline').hidden = false;
}
// episodes the listener removed by hand, or that clean-up removed: auto-download leaves them alone
const dlSkip = new Set((() => { try { return JSON.parse(localStorage.getItem('feedme.dlskip') || '[]'); } catch { return []; } })());
// the episodes not to download on their own: the latest 1,000, in memory and stored alike
const dlSkipSave = () => { for (const id of dlSkip) { if (dlSkip.size <= 1000) break; dlSkip.delete(id); } lsSet('feedme.dlskip', [...dlSkip]); };
const dlSkipAdd = id => { dlSkip.delete(id); dlSkip.add(id); dlSkipSave(); };
function dlStart(a, wifiOnly) {
  DL.set(a.id, { key: a.id, state: 'progress', p: 0 });
  native.call('download.start', { key: a.id, url: epUrl(a.audio), wifiOnly }).catch(() => {});
}
function dlRemove(id) { DL.delete(id); native.call('download.remove', { key: id }).catch(() => {}); }
function dlToggle(id) {
  const a = S.articles.get(id); if (!a?.audio) return;
  const x = DL.get(id);
  if (x) { dlRemove(id); dlSkipAdd(id); if (x.state === 'done') toast('Download removed'); }
  else { dlSkip.delete(id); dlSkipSave(); dlStart(a, false); } // asked for: now
  updateEpisodeUI();
}

// After each refresh (and at launch), in the app: clear out played, stale and orphaned downloads, then download the
// newest unplayed episodes of each podcast within the space limit. Saving recent articles runs on its own after.
let curating = false, curateAgain = false;
async function curate() {
  if (!APP_DL) return;
  if (curating || !dlReady) { curateAgain = true; return; }
  curating = true;
  try {
    const s = S.settings, now = Date.now(), limit = s.dlMaxGB * 2 ** 30;
    NET = await native.call('net').catch(() => ({}));
    const { done, running } = await native.call('download.all');
    const cur = S.articles.get(P.id)?.audio ? P.id : '';
    // 1. clean up: played, gone, or unplayed past the limit in days (unless started); then the oldest, if over space
    const kept = [];
    for (const d of done) {
      const a = S.articles.get(d.key), started = a && a.pos > 0 && !a.done;
      const stale = !started && now - d.at > s.dlKeepDays * 864e5;
      if (d.key !== cur && (!a || a.done || stale)) { dlRemove(d.key); if (stale) dlSkipAdd(d.key); }
      else kept.push(d);
    }
    let used = kept.reduce((n, d) => n + d.bytes, 0);
    for (const d of [...kept].sort((x, y) => x.at - y.at)) {
      if (used <= limit) break;
      if (d.key === cur) continue;
      dlRemove(d.key); dlSkipAdd(d.key); used -= d.bytes;
    }
    // 2. new episodes, prioritizing manual Up Next + Timely Walk Picks (including queued narrated essays)
    if (s.dlAuto > 0) {
      const avg = kept.length ? Math.max(30 * 2 ** 20, kept.reduce((n, d) => n + d.bytes, 0) / kept.length) : 80 * 2 ** 20;
      used += running.length * avg;
      const manualIds = typeof HUBS !== 'undefined' ? HUBS.loadQueue().audioManual : [];
      const manualSet = new Set(manualIds);
      const walkItems = typeof walkQueueEpisodes === 'function' ? walkQueueEpisodes({ type: 'all' }, { ignoreFilters: true }) : [];
      const priority = [];
      for (const id of manualIds) {
        const a = S.articles.get(id);
        if (a && a.audio && !a.video && !a.mediaVideo && !a.done && S.feedMap.has(a.feedId)) priority.push(a);
      }
      for (const a of walkItems) {
        if (a && a.audio && !a.video && !a.mediaVideo && !a.done && S.feedMap.has(a.feedId) && !manualSet.has(a.id)) priority.push(a);
      }
      const seenWant = new Set();
      const tryStart = a => {
        if (!a || seenWant.has(a.id)) return true;
        seenWant.add(a.id);
        if (DL.has(a.id) || dlSkip.has(a.id)) return true;
        if (!manualSet.has(a.id) && now - (a.date || 0) > s.dlKeepDays * 864e5) return true;
        if (used + avg > limit) return false;
        dlStart(a, !!s.dlWifi); used += avg;
        return true;
      };
      let room = true;
      for (const a of priority) { if (!tryStart(a)) { room = false; break; } }
      if (room) {
        const shows = new Map();
        for (const a of S.articles.values()) {
          if (!a.audio || a.video || a.mediaVideo || a.done || !S.feedMap.has(a.feedId)) continue;
          if (!shows.has(a.feedId)) shows.set(a.feedId, []);
          shows.get(a.feedId).push(a);
        }
        const want = [];
        for (const eps of shows.values()) want.push(...eps.sort((x, y) => y.date - x.date).slice(0, s.dlAuto));
        for (const a of want.sort((x, y) => y.date - x.date)) {
          if (!tryStart(a)) break;
        }
      }
    }
    const n = kept.filter(d => DL.has(d.key)).length;
    $('#s-dl-usage').textContent = (n ? `Downloads: ${(kept.filter(d => DL.has(d.key)).reduce((t, d) => t + d.bytes, 0) / 2 ** 30).toFixed(1)} GB in ${n} episode${n === 1 ? '' : 's'}. ` : '')
      + 'Played episodes are removed automatically; teaser feeds save full text offline.';
    updateEpisodeUI();
    native.call('image.prune', { days: s.keepDays }).catch(() => {});
  } catch (e) { console.error('curate', e); }
  finally {
    curating = false;
    if (curateAgain) { curateAgain = false; setTimeout(curate, 500); } else saveRecent();
  }
}

// unread teaser articles from the last few days get their full text (and, where allowed, their pictures) saved
let saving = false;
async function saveRecent() {
  if (!APP_DL || saving || !(S.settings.offlineDays > 0) || NET.online === false) return;
  saving = true;
  const pictures = APP_IMAGES && (!S.settings.dlWifi || !!NET.unmetered);
  const since = Date.now() - S.settings.offlineDays * 864e5;
  const todo = [...S.articles.values()].filter(a => a.date >= since && !a.read && a.link && !a.full && !a.audio && !a.video
    && !a.home && (a.words || 0) < 150 && Date.now() - (a.fullTried || 0) > 864e5).sort((x, y) => y.date - x.date).slice(0, 40);
  const work = async () => {
    for (let a; (a = todo.shift());) {
      try {
        const ex = await loadFull(a);
        a.full = pictures ? await keepPictures(ex.html) : ex.html; a.fullWords = ex.words; a.offline = true;
        if (a.id === S.selectedId) a.showFull = false; // open now as a teaser: don't swap it under the reader
      } catch { a.fullTried = Date.now(); }
      markDirty(a);
    }
  };
  try { await Promise.all([work(), work()]); } finally { saving = false; }
}

// the first few pictures of a saved article: the app keeps small copies and the article points at them
async function keepPictures(html) {
  const doc = new DOMParser().parseFromString(html, 'text/html');
  for (const img of [...doc.querySelectorAll('img')].slice(0, 4)) {
    const src = img.getAttribute('src') || '';
    if (!/^https?:/i.test(src)) continue;
    try {
      img.setAttribute('src', await native.call('image.save', { url: src }));
      img.setAttribute('data-src', toHttps(src)); // if the saved copy is ever missing, the reader falls back to the web
      img.removeAttribute('srcset');
      if (img.parentElement?.tagName === 'PICTURE') img.parentElement.querySelectorAll('source').forEach(x => x.remove());
    } catch {}
  }
  return doc.body.innerHTML;
}
// A page or feed as text, through accept (which may throw: its error is the fetch's). The app reads every site itself
// (NativeFetch: no CORS, no proxies); outside it (the web checks, a page served to the app in development) a plain
// fetch.
async function fetchText(url, accept = t => t) {
  try {
    const res = APP_FETCH ? await appFetch(url)
      : await fetch(location.protocol === 'https:' ? url.replace(/^http:/i, 'https:') : toHttps(url), { signal: AbortSignal.timeout(8000), cache: 'no-cache', credentials: 'omit' });
    if (!res.ok) throw new Error(`HTTP ${res.status}`);
    const text = await res.text();
    if (!text.trim()) throw new Error('Empty response');
    return accept(text);
  } catch (e) {
    const m = e?.name === 'TimeoutError' ? 'Timed out' : (e?.message || 'Network error');
    throw new Error(m === 'Failed to fetch' || m === 'Load failed' ? 'Network error' : m);
  }
}

// YouTube won't play in the app's bundled page (feedme-app://, no web address: error 153), so in the app videos play
// in our small player page on GitHub Pages (site/yt.html), which embeds YouTube from a real https site and passes
// its state on. A Debug build can point at another copy (-ytWrapper http://localhost:8612/yt.html). Elsewhere ('':
// a page served over http in development, the web checks) a video is its picture, which opens it in a browser sheet.
const YT_WRAPPER = 'https://paulgibeault.github.io/feed-me/yt.html';
const YT_WRAP = !WEB_PAGE && APP_HTTPS ? (/^https?:\/\//.test(window.native.ytWrapper || '') ? window.native.ytWrapper : YT_WRAPPER) : '';
const YT_WRAP_ORIGIN = YT_WRAP && new URL(YT_WRAP).origin;
const ytPlaysInline = () => (S.settings.ytPlaysInline === 0 || S.settings.ytPlaysInline === '0') ? '0' : '1';
const ytWrapUrl = (id, start, autoplay) => YT_WRAP + '?v=' + encodeURIComponent(id) + (start > 0 ? '&start=' + Math.floor(start) : '') + (autoplay ? '&autoplay=1' : '') + (ytPlaysInline() === '0' ? '&playsinline=0' : '');
const ytWatchUrl = (id, t) => 'https://www.youtube.com/watch?v=' + encodeURIComponent(id) + (t >= 5 ? '&t=' + Math.floor(t) + 's' : '');
// the picture that opens the video in a browser sheet: where there's no player page (offline, or YouTube said no)
const ytLink = id => `<a class="player ext" href="https://www.youtube.com/watch?v=${encodeURIComponent(id)}" target="_blank" rel="noopener" data-act="ytopen" aria-label="Play on YouTube"><img src="https://i.ytimg.com/vi/${encodeURIComponent(id)}/hqdefault.jpg" alt="" referrerpolicy="no-referrer"><span>&#9654;&#xFE0E;</span></a>`;
// YouTube start times: 90, 90s, 1m30s, 1h2m3s
const ytSecs = v => { const m = /^(?:(\d+)h)?(?:(\d+)m)?(?:(\d+)s?)?$/.exec(String(v || '').trim()); return m ? (+m[1] || 0) * 3600 + (+m[2] || 0) * 60 + (+m[3] || 0) : 0; };
const YT_ALLOW = 'autoplay; encrypted-media; picture-in-picture; fullscreen';
// in the app, a YouTube iframe in an article's (sanitized) HTML plays through the player page too (DOM transform)
function ytWrapHtml(h) {
  if (!YT_WRAP || !h || !/<iframe\b/i.test(h)) return h;
  const doc = new DOMParser().parseFromString(`<body>${h}</body>`, 'text/html');
  let changed = false;
  for (const el of doc.body.querySelectorAll('iframe[src]')) {
    const src = el.getAttribute('src') || '';
    const id = ytId(src); if (!id) continue;
    let start = 0; try { const u = new URL(src); start = ytSecs(u.searchParams.get('start') || u.searchParams.get('t')); } catch {}
    el.setAttribute('src', ytWrapUrl(id, start));
    el.setAttribute('allow', YT_ALLOW);
    el.setAttribute('data-ytw', id);
    el.textContent = '';
    changed = true;
  }
  return changed ? doc.body.innerHTML : h;
}
const YTW = {
  frames: new Map(), run: null, runTimer: 0, autoplayNext: '', yielded: false,
  lastDocSync: 0, doctorTimer: 0, lastProgT: -1, lastProgAt: 0, stallTries: 0,
  sessionHandoffOff: new Set(), showSyncBar: false, handoffReturn: null, handoffRetryTimer: 0, handoffVerifyTimer: 0, lastAppSeq: 0, bgHandoff: false,
  countdown: null, reuseFrame: null, reuseTimer: 0, reuseTarget: '',
}; // player frame window → { el, state, t, d, error, lastSave, endedNotified }

// Stored articles were cleaned by the sanitize() of the build that fetched them. SANITIZE_V goes up with any change to
// sanitize() (or what it keeps) that must reach what's already stored too: the next start cleans every stored article,
// starred ones included, again in the background, a batch at a time (resanitizeStored), and the reader cleans one it
// opens before the pass gets to it. html is cleaned again from raw (the feed's own HTML) where it's kept, else as
// stored; full (the page's text) as stored, keeping its saved pictures. Star snapshots from Home Assistant are cleaned
// as they're read (applyStars).
const SANITIZE_V = 2; // 2: HTML comments dropped (#49)
const RESAN = { todo: null, cleaned: 0 }; // todo: the ids the pass hasn't reached; cleaned: how many it changed
function resanitize(a) {
  RESAN.todo?.delete(a.id);
  const base = a.link || S.feedMap.get(a.feedId)?.url || '';
  let changed = false;
  if (a.raw || a.html) {
    const s = sanitize(a.raw || a.html, base);
    if (s.html !== a.html) { a.html = s.html; a.words = s.words; if (a.raw) a.text = s.text.slice(0, 400); changed = true; }
  }
  if (a.full) {
    const f = sanitize(a.full, base, { saved: true });
    if (f.html !== a.full) { a.full = f.html; a.fullWords = f.words; changed = true; }
  }
  if (changed) { RESAN.cleaned++; markDirty(a); }
}
// at start-up, before anything is shown: which articles the pass must clean (none when SANITIZE_V is current)
function resanitizePlan() {
  if (lsGet('feedme.sanitizeV', 0) !== SANITIZE_V) RESAN.todo = new Set(S.articles.keys());
}
async function resanitizeStored() {
  if (!RESAN.todo) return;
  try {
    let n = 0;
    for (const id of [...RESAN.todo]) {
      const a = RESAN.todo.has(id) && S.articles.get(id); // not opened (and cleaned) since, nor deleted
      if (a) resanitize(a);
      RESAN.todo.delete(id);
      if (++n % 25 === 0) await new Promise(r => setTimeout(r, 0)); // a batch at a time: the page stays responsive
    }
    lsSet('feedme.sanitizeV', SANITIZE_V);
  } catch (e) { console.warn('Feed Me: cleaning stored articles again failed', e); } // tried again next start
  finally { RESAN.todo = null; }
}

/* ---------- podcast player ---------- */
const P = { el: null, id: null, pending: 0, lastSave: 0, lastPlayed: 0, restoring: false };
// Inside the Feed Me iPhone app (ios/), episodes play through native audio: iOS freezes a web page soon after its
// audio pauses, so AirPods could pause but never resume. The app injects window.native; NativeAudio stands in for
// the <audio> element with the parts of it the player uses. Everywhere else NATIVE is null and nothing changes.
const NATIVE = window.native?.caps?.includes('audio') ? window.native : null;
class NativeAudio extends EventTarget {
  constructor() {
    super();
    this._src = ''; this._t = 0; this._rate = 1; this._gen = 0; this._nextGen = 0; this._swallow = false; this._nativeAdvanced = false;
    this.duration = NaN; this.paused = true; this.readyState = 0;
    NATIVE.on('audio', s => this._state(s));
  }
  get src() { return this._src; }
  set src(u) {
    this._src = u; this._t = P.pending || 0; this.duration = NaN; this.paused = true; this.readyState = 0; this._nativeAdvanced = false;
    // Each load gets a number, and the app's events carry it: comparing URLs would break on ones Swift re-encodes.
    // `restore` (reopening the episode at launch) lets the app's own position win: it kept counting while the page
    // was frozen in the background.
    const url = epUrl(u);
    const video = !!S.articles.get(P.id)?.mediaVideo;
    const gen = ++this._nextGen;
    this._gen = gen;
    native.call('audio.load', { url, dl: P.id || '', gen, at: P.pending || 0, rate: this._rate, restore: !!P.restoring, video }).catch(() => {});
  }
  get currentTime() { return this._t; }
  set currentTime(t) { if (this._swallow || !this._src) return; this._t = t; native.call('audio.seek', { t }).catch(() => {}); }
  get playbackRate() { return this._rate; }
  set playbackRate(r) { this._rate = r; native.call('audio.rate', { r }).catch(() => {}); }
  get defaultPlaybackRate() { return this._rate; }
  set defaultPlaybackRate(r) { this.playbackRate = r; }
  play() {
    if (!this._src) return Promise.reject(new DOMException('No episode', 'NotSupportedError'));
    const gen = this._gen;
    return native.call('audio.play').then(() => { if (gen === this._gen) this.paused = false; }); // only once the app has started it
  }
  pause() { native.call('audio.pause').catch(() => {}); }
  load() {}
  removeAttribute(k) {
    if (k !== 'src') return;
    this._src = ''; this._t = 0; this.duration = NaN; this.paused = true; this.readyState = 0;
    native.call('audio.unload').catch(() => {});
  }
  setMeta(m) { native.call('audio.meta', m).catch(() => {}); }
  _state(s) {
    if (Array.isArray(s.finished) && s.finished.length) {
      reconcileFinishedAudio(s.finished);
    }
    if (s.type === 'advanced' && s.id) {
      const ep = S.articles.get(s.id);
      if (ep?.audio) {
        if (P.id && P.id !== s.id) savePos();
        P.id = s.id; P.pending = 0; ep.done = false;
        S.settings.playing = s.id; saveSettings();
        this._src = ep.audio;
        this._gen = Number.isFinite(s.gen) ? s.gen : -1;
        if (isFinite(s.t)) this._t = s.t;
        this.duration = s.d > 0 ? s.d : NaN;
        this.paused = !!s.paused;
        this.readyState = 0;
        this._rate = (Number.isFinite(s.rate) && s.rate > 0) ? s.rate : speedForFeed(ep.feedId);
        this._nativeAdvanced = false;
        HUBS.onPlayStart(s.id);
        updateMini(); updateEpisodeUI();
        if ($('#dlg-queue')?.open) renderQueueDialog();
        syncNativeAudioQueue();
      }
      return;
    }
    if (!this._src || s.gen !== this._gen) return; // left over from the episode before
    if (isFinite(s.t)) this._t = s.t;
    if (s.d > 0) this.duration = s.d;
    this.paused = !!s.paused;
    if (s.type === 'loadedmetadata') {
      this.readyState = 1;
      // when the app chose the start itself (episode already playing, or its newer saved place), skip the usual
      // seek-on-load to the page's older position
      this._swallow = !!s.own;
      try { this.dispatchEvent(new Event('loadedmetadata')); } finally { this._swallow = false; }
      return;
    }
    if (s.type === 'ended') {
      if (s.sleepStopped) {
        NP.sleepMins = 0; NP.sleepAt = 0; clearInterval(NP.sleepTimer); NP.sleepTimer = 0;
        npSync(); updateVideoUI(); syncNativeAudioQueue();
        if ($('#dlg-queue')?.open) renderQueueDialog();
        toast('Sleep timer: stopped at end of episode');
      }
      this._nativeAdvanced = !!s.advancedTo;
      this.why = s.error || '';
      try {
        this.dispatchEvent(new CustomEvent('ended', {
          detail: { skipAdvance: !!s.advancedTo, sleepStopped: !!s.sleepStopped, finishedId: s.finishedId || '' },
        }));
      } finally { this._nativeAdvanced = false; }
      return;
    }
    this.why = s.error || ''; // e.g. "This site only works over http…"
    this.dispatchEvent(new Event(s.type));
  }
}
const SPEEDS = [1, 1.25, 1.5, 1.75, 2, 0.8];
const fmtTime = s => { s = Math.max(0, Math.floor(s || 0)); const h = Math.floor(s / 3600), m = Math.floor(s % 3600 / 60), x = String(s % 60).padStart(2, '0'); return h ? `${h}:${String(m).padStart(2, '0')}:${x}` : `${m}:${x}`; };
const fmtDur = s => s >= 3600 ? `${Math.floor(s / 3600)} hr ${Math.round(s % 3600 / 60)} min` : `${Math.max(1, Math.round(s / 60))} min`;
const shortDur = s => s >= 3600 ? `${Math.floor(s / 3600)}h ${Math.round(s % 3600 / 60)}m` : `${Math.max(1, Math.round(s / 60))}m`;
// "12m left" for a started episode, the length otherwise
function epLeft(a) {
  if (a.done) return 'Played';
  if (a.pos && a.dur) return shortDur(a.dur - a.pos) + ' left';
  if (a.pos && a.video) return fmtTime(a.pos);
  return a.dur ? shortDur(a.dur) : '';
}
const playing = () => P.el && !P.el.paused;

function playerInit() {
  const au = P.el = NATIVE ? new NativeAudio() : $('#player');
  // a podcast, not a sound effect: keeps playing with the silent switch on and in the background
  try { if (navigator.audioSession) navigator.audioSession.type = 'playback'; } catch {}
  $('#mini-back').innerHTML = ic('rew') + '<small>15</small>';
  $('#mini-fwd').innerHTML = ic('fwd') + '<small>30</small>';
  au.addEventListener('loadedmetadata', () => {
    if (P.pending) { au.currentTime = P.pending; P.pending = 0; }
    const a = S.articles.get(P.id);
    if (a && isFinite(au.duration) && Math.abs((a.dur || 0) - au.duration) > 5) { a.dur = Math.round(au.duration); markDirty(a); }
    tick();
  });
  au.addEventListener('timeupdate', () => { tick(); if (Date.now() - P.lastSave > 5000) savePos(); });
  for (const ev of ['play', 'pause']) au.addEventListener(ev, () => { P.lastPlayed = Date.now(); if (ev === 'play') { ytSend('pause'); ytDoctorStop(); ytYield(false); } if (ev === 'pause') { savePos(); flush(); } updateMini(); updateEpisodeUI(); });
  if (NATIVE) NATIVE.on('app', s => {
    if (s.seq && s.seq < YTW.lastAppSeq) return;
    if (s.seq) YTW.lastAppSeq = s.seq;
    const alignMiniToHandoffAudio = (audioId, audioT, isPlaying) => {
      const pod = audioId && S.articles.get(audioId);
      if (!pod || !pod.audio) return;
      P.id = pod.id; P.pending = 0; pod.done = false;
      S.settings.playing = pod.id; saveSettings();
      if (P.el instanceof NativeAudio) {
        const gen = ++P.el._nextGen;
        P.el._gen = gen;
        P.el._src = pod.audio; P.el._t = audioT || pod.pos || 0; P.el.paused = !isPlaying; P.el.readyState = 1;
        native.call('audio.load', { url: epUrl(pod.audio), dl: pod.id, gen, at: P.el._t, rate: P.el._rate, restore: true, video: false }).catch(() => {});
      }
      updateMini(); updateEpisodeUI();
    };
    if (s.state === 'resign' && s.handoff === 'prepare') {
      const { vid } = pairRole(S.articles.get(S.selectedId));
      if (vid) {
        const { f } = ytCurrent();
        YTW.bgHandoff = true;
        clearTimeout(YTW.handoffRetryTimer); YTW.handoffRetryTimer = 0;
        clearTimeout(YTW.handoffVerifyTimer); YTW.handoffVerifyTimer = 0;
        ytSavePos(vid, true);
        ytSend('pause');
        ytDoctorStop();
        if (f) f.state = 2;
        updateVideoUI();
      }
    } else if (s.state === 'background') {
      const { vid } = pairRole(S.articles.get(S.selectedId));
      if (vid) {
        const { f } = ytCurrent();
        if (s.handoff === 'to-audio') {
          YTW.bgHandoff = true;
          clearTimeout(YTW.handoffRetryTimer); YTW.handoffRetryTimer = 0;
          clearTimeout(YTW.handoffVerifyTimer); YTW.handoffVerifyTimer = 0;
          ytSavePos(vid, true);
          ytSend('pause');
          setTimeout(() => { if (YTW.bgHandoff) ytSend('pause'); }, 150);
          ytDoctorStop();
          if (f) f.state = 2;
          updateVideoUI();
        } else if (s.pip) {
          // Fullscreen or Picture in Picture: save position only—never force-pause or steal its remote commands!
          if (f && f.t > 0) ytSavePos(vid, false);
        } else {
          // Unpaired inline video: save position cleanly; don't clobber audio session / remote commands.
          if (f && (f.state === 1 || f.state === 3 || f.t > 0)) ytSavePos(vid, true);
        }
      }
    } else if (s.state === 'foreground') {
      // Side-Button lock blink: native is holding media suspended for 350 ms to see if didEnterBackground follows.
      if (s.prepPending) return;
      YTW.bgHandoff = false;
      if (Array.isArray(s.finishedAudioIds) && s.finishedAudioIds.length) {
        reconcileFinishedAudio(s.finishedAudioIds);
      }
      const pod = s.audioId ? S.articles.get(s.audioId) : null;
      const vid = s.ytArticleId ? S.articles.get(s.ytArticleId) : pairRole(S.articles.get(S.selectedId)).vid;
      if (pod && Number.isFinite(s.audioT) && s.audioT > 0) {
        pod.done = false; pod.pos = Math.floor(s.audioT); markDirty(pod);
      }
      if (vid && Number.isFinite(s.videoT) && s.videoT >= 0 && !vid.done) {
        vid.pos = Math.floor(s.videoT); markDirty(vid);
      }
      if (s.handoff === 'to-video' && s.resume && vid) {
        if (pod && P.id === pod.id && P.el) P.el.paused = true;
        const { a: curVid, el } = ytCurrent();
        if (curVid && curVid.id === vid.id && el) {
          YTW.handoffReturn = { vidId: vid.id, at: Date.now(), delta: 0, t0: Date.now() };
          // Skip P.el.pause() so native handoffFadeOutAndYield completes its 220ms fade without clearing intent.
          const targetT = s.videoT || 0;
          ytSeek(targetT, true, { skipAudioPause: true });
          clearTimeout(YTW.handoffRetryTimer);
          clearTimeout(YTW.handoffVerifyTimer);
          const expectId = vid.id;
          // One gentle play nudge after native fade-out (220ms) finishes releasing AVAudioSession.
          YTW.handoffRetryTimer = setTimeout(() => {
            YTW.handoffRetryTimer = 0;
            const { a: nowVid, el: nowEl, f } = ytCurrent();
            if (!nowVid || nowVid.id !== expectId || !nowEl || YTW.bgHandoff) return;
            if (!f || (f.state !== 1 && f.state !== 3)) ytPost(nowEl, 'play');
          }, 550);
          YTW.handoffVerifyTimer = setTimeout(() => {
            YTW.handoffVerifyTimer = 0;
            const { a: nowVid, f } = ytCurrent();
            if (!nowVid || nowVid.id !== expectId || YTW.bgHandoff) return;
            if (!f || (f.state !== 1 && f.state !== 3)) {
              toast(`Video ready at ${fmtTime(targetT)}`, 'Play', () => ytSeek(targetT, true));
            }
          }, 2600);
        }
        updateMini(); updateVideoUI();
      } else if (s.handoff === 'sync-paused' && vid) {
        alignMiniToHandoffAudio(s.audioId, s.audioT, false);
        const { a: curVid, el } = ytCurrent();
        if (curVid && curVid.id === vid.id && el) ytSeek(s.videoT || 0, false);
        updateVideoUI();
      } else if (s.handoff === 'kept-audio') {
        alignMiniToHandoffAudio(s.audioId, s.audioT, true);
        updateVideoUI();
      }
      doctorSync(true);
    }
  });
  if (nativeHas('doctor')) window.native.on('doctor', s => {
    if (s.status === 'stall-failed') toast('Stream stalled — tap Play to retry');
    if ($('#dlg-doctor')?.open) refreshDoctorDialog();
  });
  au.addEventListener('ended', finishEpisode);
  au.addEventListener('error', () => { if (au.src && P.id) toast(au.why || "Couldn't play this episode"); updateMini(); });
  const persist = () => { savePos(); ytSavePos(S.articles.get(S.selectedId), true); flush(); };
  addEventListener('pagehide', persist); // leaving the screen: onVisibility

  $('#mini-play').onclick = () => togglePlay(P.id);
  $('#mini-back').onclick = () => skip(-15);
  $('#mini-fwd').onclick = () => skip(30);
  $('#mini-speed').onclick = cycleSpeed;
  $('#mini-close').onclick = () => { au.pause(); savePos(); P.id = null; au.removeAttribute('src'); au.load(); S.settings.playing = null; saveSettings(); updateMini(); updateEpisodeUI(); syncNativeAudioQueue(); };
  $('#mini-open').onclick = npShow;
  npInit();
  const seek = $('#mini-seek');
  seek.addEventListener('input', () => { if (isFinite(au.duration)) { au.currentTime = seek.value / 1000 * au.duration; tick(); } });

  // come back to the episode you were listening to, paused where you left it
  if (S.settings.playing && S.articles.get(S.settings.playing)?.audio) {
    P.restoring = true; try { playEpisode(S.settings.playing, { autoplay: false }); } finally { P.restoring = false; }
  }
  syncRemoteNext();
  syncNativeAudioQueue();
  if (NATIVE) {
    native.call('audio.state').then(st => {
      if (!st) return;
      if (Array.isArray(st.finished) && st.finished.length) reconcileFinishedAudio(st.finished);
      if (st.gen === -1 && st.key && st.key !== P.id && !st.handoffOwned && S.articles.get(st.key)?.audio && P.el instanceof NativeAudio) {
        const ep = S.articles.get(st.key);
        P.id = ep.id; P.pending = 0; ep.done = false;
        S.settings.playing = ep.id; saveSettings();
        P.el._src = ep.audio; P.el._gen = -1;
        if (isFinite(st.t)) P.el._t = st.t;
        if (st.d > 0) P.el.duration = st.d;
        P.el.paused = !!st.paused;
        P.el._rate = (Number.isFinite(st.rate) && st.rate > 0) ? st.rate : speedForFeed(ep.feedId);
        updateMini(); updateEpisodeUI(); syncNativeAudioQueue();
      }
    }).catch(() => {});
  }
  dlInit();
}

function playEpisode(id, { at = null, autoplay = true } = {}) {
  const a = S.articles.get(id); if (!a?.audio) return;
  const au = P.el;
  const switched = P.id !== id;
  if (switched) {
    savePos();
    P.id = id; S.settings.playing = id; saveSettings();
    if (a.done && at == null) { a.done = false; a.pos = 0; }
    P.pending = at ?? (a.pos || 0);
    au.src = a.audio;
    const sp = speedForFeed(a.feedId);
    au.playbackRate = au.defaultPlaybackRate = sp;
    const f = S.feedMap.get(a.feedId);
    if (NATIVE) au.setMeta({ title: a.title, artist: f?.title || '', art: a.image || f?.image || '' });
  } else if (at != null) { if (au.readyState) au.currentTime = at; else P.pending = at; }
  if (autoplay) {
    if (!P.restoring) HUBS.onPlayStart(id);
    au.play().catch(e => { if (e.name !== 'AbortError') toast("Couldn't play this episode"); });
  }
  if (switched) syncNativeAudioQueue();
  updateMini(); updateEpisodeUI();
}
function cycleSpeed() {
  const a = P.id ? S.articles.get(P.id) : null;
  const cur = speedForFeed(a?.feedId);
  const idx = SPEEDS.indexOf(cur);
  const sp = SPEEDS[(idx >= 0 ? idx + 1 : 0) % SPEEDS.length];
  if (a?.feedId) {
    S.settings.showSpeeds = isObj(S.settings.showSpeeds) ? { ...S.settings.showSpeeds } : {};
    S.settings.showSpeeds[a.feedId] = sp;
  } else {
    S.settings.speed = sp;
  }
  saveSettings();
  if (P.el) P.el.playbackRate = P.el.defaultPlaybackRate = sp;
  updateMini();
  syncNativeAudioQueue();
}
// the episode in the reader
function showEpisode() {
  const a = S.articles.get(P.id); if (!a) return;
  if (!S.list.includes(a.id)) setView(a.feedId && S.feedMap.has(a.feedId) ? { type: 'feed', id: a.feedId } : { type: a.video ? 'video' : 'audio' });
  selectArticle(a.id);
}
function togglePlay(id) {
  if (!id) return;
  if (id === P.id && playing()) P.el.pause(); else playEpisode(id);
}
function skip(d) {
  const au = P.el; if (!P.id) return;
  au.currentTime = Math.max(0, Math.min((au.duration || Infinity) - 1, au.currentTime + d)); tick();
}
function savePos() {
  const a = S.articles.get(P.id); if (!a || !P.el || P.pending) return;
  P.lastSave = Date.now();
  const t = Math.floor(P.el.currentTime || 0);
  if (t && t !== a.pos) { a.pos = t; markDirty(a); syncPairedState(a, { pos: t }); }
}
function watchVideo(id) {
  const a = S.articles.get(id); if (!a) return;
  const { vid, pod } = pairRole(a);
  if (vid && pod && !a.mediaVideo) {
    savePos();
    const curT = P.id === pod.id && P.el ? P.el.currentTime : (pod.pos || 0);
    if (P.el && !P.el.paused) P.el.pause();
    const off = epOffset(vid.id, vid.feedId);
    vid.pos = Math.max(0, Math.floor(curT - off));
    vid.done = false; markDirty(vid);
    YTW.autoplayNext = vid.id;
    const open = () => {
      if (!S.list.includes(vid.id) && !S.list.includes(pod.id)) setView({ type: 'video' });
      selectArticle(S.list.includes(vid.id) ? vid.id : pod.id);
    };
    if (NP.open) npHide(open); else open();
    return;
  }
  if (!a.audio || !a.mediaVideo) return;
  playEpisode(id, { autoplay: true });
  if (nativeHas('video')) native.call('audio.video', { play: true }).catch(() => {});
}
function nextEpisode(id = P.id) {
  if (typeof HUBS !== 'undefined') {
    for (const qid of HUBS.orderedQueue('audio', id).all) {
      const a = S.articles.get(qid);
      if (a?.audio && !a.done && a.id !== id) return a;
    }
  }
  const i = S.list.indexOf(id);
  if (i >= 0) {
    for (let j = i + 1; j < S.list.length; j++) { const a = S.articles.get(S.list[j]); if (a?.audio && !a.done && a.id !== id) return a; }
    for (let j = 0; j < i; j++) { const a = S.articles.get(S.list[j]); if (a?.audio && !a.done && a.id !== id) return a; }
  }
  let best = null;
  for (const a of S.articles.values()) {
    if (a.audio && !a.done && a.id !== id && S.feedMap.has(a.feedId) && (!best || a.date > best.date)) best = a;
  }
  return best;
}
function playNextEpisode() {
  const nx = nextEpisode(P.id);
  if (!nx) { toast('No more unplayed episodes'); return; }
  const prevId = P.id, prevAt = P.el ? P.el.currentTime : 0;
  savePos();
  haptic('selection');
  playEpisode(nx.id, { autoplay: true });
  toast(`Up next: ${nx.title}`, prevId ? 'Undo' : null, prevId ? () => playEpisode(prevId, { at: prevAt, autoplay: true }) : null);
}
function reconcileFinishedAudio(ids) {
  const list = (Array.isArray(ids) ? ids : []).filter(id => typeof id === 'string' && id);
  if (!list.length) return;
  let changed = false;
  for (const id of list) {
    const a = S.articles.get(id);
    if (a && !a.done) {
      a.done = true; a.pos = 0;
      if (DL.get(id)?.state === 'done') dlRemove(id);
      if (!a.read) { a.read = true; scheduleNavOnly(); }
      markDirty(a); syncPairedState(a, { done: true, read: true });
      HUBS.onPlayFinish(id);
      updateItem(a);
      changed = true;
    } else {
      HUBS.removeFromQueue(id);
    }
  }
  if (changed) {
    flush(); updateMini(); updateEpisodeUI(); widgetSnapshot();
    if ($('#dlg-queue')?.open) renderQueueDialog();
  }
  syncNativeAudioQueue();
  if (nativeHas('queue')) native.call('audio.ackFinished', { ids: list }).catch(() => {});
}
function finishEpisode(ev) {
  const a = S.articles.get(P.id); if (!a) return;
  const wasDone = !!a.done;
  const nativeAdvanced = !!(ev?.detail?.skipAdvance || P.el?._nativeAdvanced);
  const nativeSleepStopped = !!ev?.detail?.sleepStopped;
  a.done = true; a.pos = 0;
  if (DL.get(a.id)?.state === 'done') dlRemove(a.id); // played: free the space
  if (!a.read) { a.read = true; scheduleNavOnly(); }
  if (!wasDone) {
    markDirty(a); syncPairedState(a, { done: true, read: true }); HUBS.onPlayFinish(a.id);
  }
  updateItem(a); updateMini(); updateEpisodeUI(); widgetSnapshot();
  if ($('#dlg-queue')?.open) renderQueueDialog();
  if (nativeSleepStopped) return;
  if (NP.sleepMins === 'end') {
    NP.sleepMins = 0; NP.sleepAt = 0; clearInterval(NP.sleepTimer); NP.sleepTimer = 0;
    if (NATIVE) native.call('audio.sleep', { secs: 0, endOfTrack: false }).catch(() => {});
    npSync(); updateVideoUI(); syncNativeAudioQueue();
    toast('Sleep timer: stopped at end of episode');
    return;
  }
  if (nativeAdvanced) return;
  const nx = nextEpisode(a.id);
  if (S.settings.autoplayNext !== false && nx) {
    playEpisode(nx.id, { autoplay: true });
    toast(`Up next: ${nx.title}`, 'Undo', () => playEpisode(a.id, { at: 0, autoplay: true }));
  } else if (nx) {
    toast('Episode finished', 'Play next', () => playEpisode(nx.id, { autoplay: true }));
  }
}
// progress readouts: mini player, reader episode header, lock screen
function tick() {
  const au = P.el, d = au.duration, t = au.currentTime;
  const known = isFinite(d) && d > 0;
  const seek = $('#mini-seek');
  if (known && document.activeElement !== seek) seek.value = Math.round(t / d * 1000);
  seek.style.setProperty('--p', known ? (t / d * 100) + '%' : '0%');
  const f = S.feedMap.get(S.articles.get(P.id)?.feedId);
  $('#mini-sub').textContent = `${fmtTime(t)}${known ? ' / ' + fmtTime(d) : ''}${f ? ' · ' + f.title : ''}`;
  if (S.selectedId === P.id || pairRole(S.articles.get(S.selectedId)).pod?.id === P.id) updateEpisodeUI();
  npTick();
}
// the paired podcast, paused, under its own video is the same show twice: the video's controls and Listen stand in for
// the mini player until the audio plays or the reader closes
function miniDup() {
  const a = S.articles.get(P.id);
  const dup = !!a && !playing() && document.body.classList.contains('reading') && pairRole(S.articles.get(S.selectedId)).pod?.id === P.id;
  document.body.classList.toggle('has-mini', !!a && !dup);
}
function updateMini() {
  const a = S.articles.get(P.id);
  miniDup();
  if (!a) { npHide(); return; }
  $('#mini-art').src = a.image || '';
  $('#mini-title').textContent = a.title;
  const on = playing();
  $('#mini-play').innerHTML = ic(on ? 'pause' : 'play', 'fill');
  $('#mini-play').setAttribute('aria-label', on ? 'Pause' : 'Play'); $('#mini-play').title = on ? 'Pause' : 'Play';
  const sp = speedForFeed(a.feedId);
  const showName = S.feedMap.get(a.feedId)?.title || '';
  $('#mini-speed').textContent = sp + '×';
  $('#mini-speed').title = showName ? `Playback speed for ${showName}` : 'Playback speed';
  $('#mini-speed').setAttribute('aria-label', showName ? `Playback speed for ${showName}, ${sp} times` : `Playback speed, ${sp} times`);
  $('#mini-open').setAttribute('aria-label', `${a.title}. Open the player`);
  tick(); npSync();
}
function updateEpisodeUI() {
  hubUpdateNarrUI();
  const epEl = $('#rbody .episode'), b = epEl && $('[data-act=play]', epEl);
  const a = S.articles.get(epEl?.dataset.aid || S.selectedId);
  if (!a?.audio || !b) return;
  const cur = a.id === P.id, on = cur && playing();
  const t = cur && !P.pending ? P.el.currentTime : (a.pos || 0);
  const d = (cur && isFinite(P.el.duration) && P.el.duration) || a.dur || 0;
  b.innerHTML = ic(on ? 'pause' : 'play', 'fill') + (on ? 'Pause' : t > 1 ? 'Resume' : a.done ? 'Play again' : a.mediaVideo ? 'Play video' : 'Play episode');
  $('#rbody .ep-time').textContent = a.done && !cur ? 'Played' : t > 1 && d ? `${fmtTime(t)} of ${fmtTime(d)} · ${fmtDur(d - t)} left` : d ? fmtDur(d) : '';
  $('#rbody .ep-bar i').style.width = d ? Math.min(100, t / d * 100) + '%' : '0';
  const dl = $('#rbody .episode [data-act=dl]');
  if (dl) {
    const x = DL.get(a.id), waiting = x?.state === 'progress' && !x.p && S.settings.dlWifi && NET.unmetered === false;
    dl.innerHTML = !x ? ic('download') + 'Download' : x.state === 'done' ? ic('check') + 'Downloaded' : ic('download') + (waiting ? 'Waiting for Wi-Fi' : Math.round((x.p || 0) * 100) + '%');
    dl.title = !x ? 'Download to listen offline' : x.state === 'done' ? 'Remove the download' : 'Cancel the download';
  }
}
// "12:34" / "1:02:03" in show notes → tap to jump there
function linkTimestamps(root, dur) {
  if (!root) return;
  const re = /(^|[^\d:])((?:\d{1,2}:)?\d{1,2}:\d{2})(?![\d:])/g;
  const w = document.createTreeWalker(root, NodeFilter.SHOW_TEXT), nodes = [];
  while (w.nextNode()) if (/\d:\d\d/.test(w.currentNode.nodeValue) && !w.currentNode.parentElement.closest('a,button,code,pre')) nodes.push(w.currentNode);
  for (const n of nodes) {
    const v = n.nodeValue; let last = 0, m, frag = null;
    re.lastIndex = 0;
    while ((m = re.exec(v))) {
      const secs = parseDur(m[2]);
      if (dur && secs > dur + 60) continue;
      frag ||= document.createDocumentFragment();
      const start = m.index + m[1].length;
      frag.append(v.slice(last, start));
      const btn = document.createElement('button');
      btn.className = 'ts'; btn.dataset.act = 'seek'; btn.dataset.t = secs; btn.textContent = m[2]; btn.title = 'Play from ' + m[2];
      frag.append(btn); last = start + m[2].length;
    }
    if (frag) { frag.append(v.slice(last)); n.replaceWith(frag); }
  }
}

/* ---------- full-screen player ----------
   Tap the mini player (or start an episode on the phone) for a full-screen player: a big scrubber that gets finer
   as you slide away from it, the show notes' timestamps as chapter marks, large ±skips, double-tap the artwork,
   and ad skipping: each tap jumps a minute, Undo goes back to where the run of skips began. */
const NP = { open: false, id: null, chapters: [], ticksFor: '', cur: -1, drag: null, run: null, runTimer: 0, taps: null, sleepAt: 0, sleepMins: 0, popping: false, after: null };
const AD_STEP = 60, SLEEPS = [0, 15, 30, 45, 60, 'end'];

// "12:34 Topic" lines in the show notes → [{ t, label }]
function episodeChapters(a, dur) {
  const tpl = document.createElement('template');
  tpl.innerHTML = (a.html || '').replace(/<br\s*\/?>|<\/(p|li|div|h[1-6]|tr|dt|dd|blockquote)>/gi, '\n');
  const out = new Map(), re = /(^|[^\d:])((?:\d{1,2}:)?\d{1,2}:\d{2})(?![\d:])/g;
  const trim = x => x.replace(/^[\s\-–—:|()[\]•·.,>]+|[\s\-–—:|()[\]•·,(<]+$/g, '').trim();
  for (const line of tpl.content.textContent.split('\n')) {
    const ms = [...line.matchAll(re)];
    ms.forEach((m, i) => {
      const t = parseDur(m[2]); if (dur && t > dur + 60) return;
      const at = m.index + m[1].length, after = trim(line.slice(at + m[2].length, i + 1 < ms.length ? ms[i + 1].index + ms[i + 1][1].length : line.length));
      const label = after || (ms.length === 1 ? trim(line.slice(0, at)) : '');
      if (!out.has(t) || !out.get(t)) out.set(t, label.slice(0, 90));
    });
  }
  return [...out].map(([t, label]) => ({ t, label })).sort((x, y) => x.t - y.t);
}
const npDur = () => { const d = P.el.duration; return isFinite(d) && d > 0 ? d : S.articles.get(P.id)?.dur || 0; };
const npTime = () => P.pending || P.el.currentTime || 0;
const npChapterAt = t => { let k = -1; for (let i = 0; i < NP.chapters.length && NP.chapters[i].t <= t + .5; i++) k = i; return k; };

function npShow() {
  if (!S.articles.get(P.id)) return;
  if (!NP.open) {
    NP.open = true;
    const el = $('#np'); el.inert = false; el.classList.add('open'); el.style.transform = ''; document.body.classList.add('np-open');
    history.pushState({ np: 1 }, '');
    NP.from = document.activeElement;
    npSync(); $('#np-close').focus({ preventScroll: true });
    return;
  }
  npSync();
}
// close; `then` runs once the history entry is gone (so it can push its own, e.g. opening the reader)
function npHide(then) {
  if (!NP.open) return then?.();
  NP.open = false; NP.drag = null;
  const el = $('#np'); el.classList.remove('open', 'dragging'); el.style.transform = ''; el.inert = true; document.body.classList.remove('np-open');
  a11yLayers(); // what was behind the player isn't inert now, so it can take the focus
  // focus was in the player (or nowhere: Safari drops it to the page on a tap of a button) → back where it came from
  if (!document.activeElement || document.activeElement === document.body || el.contains(document.activeElement)) {
    document.activeElement?.blur();
    // back to what opened it (Safari doesn't focus a button on a tap: then the episode's Play, or the mini player)
    const from = NP.from !== document.body && NP.from?.isConnected && !NP.from.closest('#np,[inert]') && NP.from;
    const back = from || (document.body.classList.contains('reading') && $('#rbody .episode [data-act=play]')) || $('#mini-open');
    if (document.body.classList.contains('has-mini') || NP.from?.isConnected) focusSoon(back);
  }
  if (history.state?.np) { NP.popping = true; NP.after = then || null; history.back(); } else then?.();
}
function npPopped() {
  if (NP.popping) { NP.popping = false; const f = NP.after; NP.after = null; f?.(); return true; }
  if (NP.open) { npHide(); return true; }
  return false;
}

// labels and buttons; the moving parts are in npTick
function npSync() {
  if (!NP.open) return;
  const a = S.articles.get(P.id); if (!a) return npHide();
  if (NP.id !== a.id) {
    NP.id = a.id; NP.chapters = episodeChapters(a, npDur()); NP.ticksFor = ''; NP.cur = -2;
    NP.run = null; $('#np-stage').classList.remove('chaps');
    const f = S.feedMap.get(a.feedId);
    $('#np-img').src = $('#np-bg').src = a.image || '';
    $('#np-title').textContent = a.title; $('#np-show').textContent = f?.title || '';
    $('#np-chaps').innerHTML = NP.chapters.map((c, i) => `<li><button data-t="${c.t}"><span>${fmtTime(c.t)}</span>${esc(c.label || 'Chapter ' + (i + 1))}</button></li>`).join('');
  }
  const on = playing();
  $('#np-play').innerHTML = ic(on ? 'pause' : 'play', on ? 'pause' : 'play'); $('#np-play').setAttribute('aria-label', on ? 'Pause' : 'Play');
  const sp = speedForFeed(a.feedId);
  const showName = S.feedMap.get(a.feedId)?.title || '';
  $('#np-speed').textContent = sp + '×';
  $('#np-speed').title = showName ? `Playback speed for ${showName}` : 'Playback speed';
  $('#np-speed').setAttribute('aria-label', showName ? `Playback speed for ${showName}, ${sp} times` : `Playback speed, ${sp} times`);
  const endSleep = NP.sleepMins === 'end';
  const left = !endSleep && NP.sleepAt ? Math.max(1, Math.ceil((NP.sleepAt - Date.now()) / 60e3)) : 0;
  $('#np-sleep').innerHTML = ic('moon') + (endSleep ? 'End of show' : left ? left + ' min' : 'Sleep');
  $('#np-sleep').classList.toggle('on', endSleep || !!left);
  $('#np-sleep').setAttribute('aria-label', endSleep ? 'Sleep timer, end of current show' : left ? `Sleep timer, ${left} minute${left === 1 ? '' : 's'} left` : 'Sleep timer, off');
  const cb = $('#np-chapbtn'), list = $('#np-stage').classList.contains('chaps');
  cb.hidden = !NP.chapters.length; cb.innerHTML = ic('list') + 'Chapters'; cb.classList.toggle('on', list); cb.setAttribute('aria-pressed', list);
  const qb = $('#np-queue');
  if (qb) {
    const qn = HUBS.orderedQueue('audio', a.id).all.length;
    qb.innerHTML = ic('list') + (qn ? `Queue (${qn})` : 'Queue');
    qb.classList.toggle('on', qn > 0);
    qb.setAttribute('aria-label', qn ? `Up Next queue, ${qn} item${qn === 1 ? '' : 's'}` : 'Up Next queue');
  }
  const vb = $('#np-video');
  const hasPairedVid = !!pairRole(a).vid;
  if (vb) { vb.hidden = !((a.mediaVideo && nativeHas('video')) || hasPairedVid); vb.innerHTML = ic('tv') + 'Video'; vb.setAttribute('aria-label', 'Watch video'); }
  const nb = $('#np-next'), nx = nextEpisode(a.id);
  if (nb) { nb.hidden = !nx; nb.innerHTML = ic('next') + 'Next'; nb.setAttribute('aria-label', nx ? `Next: ${nx.title}` : 'Next'); }
  $('#np-ad').innerHTML = ic('skipad') + 'Skip ad' + `<small>${NP.run ? fmtTime(NP.run.n) + ' skipped' : '+1 min'}</small>`;
  $('#np-ad').setAttribute('aria-label', 'Skip ad, ahead 1 minute' + (NP.run ? `, ${fmtTime(NP.run.n)} skipped so far` : ''));
  $('#np-undo').hidden = !NP.run;
  npTick();
}
function npTick() {
  if (!NP.open || !P.el) return;
  if (NP.sleepAt && Date.now() >= NP.sleepAt) sleepNow();
  const d = npDur(), g = NP.drag, t = g ? g.v : npTime(), pct = d ? Math.min(100, t / d * 100) : 0;
  $('#np-fill').style.width = pct + '%'; $('#np-thumb').style.left = pct + '%';
  $('#np-el').textContent = fmtTime(t); $('#np-left').textContent = d ? '−' + fmtTime(d - t) : '';
  const sc = $('#np-scrub'); sc.setAttribute('aria-valuemax', Math.round(d)); sc.setAttribute('aria-valuenow', Math.round(t)); sc.setAttribute('aria-valuetext', fmtTime(t) + (d ? ' of ' + fmtTime(d) + ', ' + fmtDur(d - t) + ' left' : ''));
  if (d && NP.ticksFor !== NP.id + d) {
    NP.ticksFor = NP.id + d;
    $('#np-ticks').innerHTML = NP.chapters.filter(c => c.t > 0 && c.t < d).map(c => `<i style="left:${c.t / d * 100}%"></i>`).join('');
  }
  const k = npChapterAt(t);
  if (g) {
    $('.np-bubble').style.left = Math.min(Math.max(pct, 12), 88) + '%';
    $('#np-bt').textContent = fmtTime(t);
    $('#np-bs').textContent = g.rate < 1 ? (g.rate === .5 ? 'Half-speed' : g.rate === .25 ? 'Quarter-speed' : 'Fine') + ' scrubbing' : k >= 0 ? NP.chapters[k].label : '';
  }
  if (k !== NP.cur) {
    NP.cur = k;
    $('#np-chap').textContent = k >= 0 ? NP.chapters[k].label : '';
    $$('#np-chaps li').forEach((li, i) => li.classList.toggle('cur', i === k));
  }
}

function seekTo(t) { playEpisode(P.id, { at: Math.max(0, t), autoplay: false }); }
function adSkip() {
  if (!P.id) return;
  const r = NP.run || (NP.run = { from: npTime(), n: 0 });
  const b = P.el.currentTime; skip(AD_STEP); r.n += Math.max(0, Math.round(P.el.currentTime - b));
  clearTimeout(NP.runTimer); NP.runTimer = setTimeout(() => { NP.run = null; npSync(); }, 30e3);
  npSync();
}
function adUndo() {
  const r = NP.run; if (!r) return;
  NP.run = null; clearTimeout(NP.runTimer); seekTo(r.from); npSync();
}
function cycleSleep() {
  const idx = SLEEPS.indexOf(NP.sleepMins);
  const m = SLEEPS[(idx >= 0 ? idx + 1 : 0) % SLEEPS.length];
  NP.sleepMins = m;
  clearInterval(NP.sleepTimer); NP.sleepTimer = 0;
  if (m === 'end') {
    NP.sleepAt = 0;
    if (NATIVE) native.call('audio.sleep', { secs: 0, endOfTrack: true }).catch(() => {});
    toast('Sleep timer: end of current show');
  } else {
    NP.sleepAt = m ? Date.now() + m * 60e3 : 0;
    if (m) NP.sleepTimer = setInterval(() => { if (Date.now() >= NP.sleepAt) sleepNow(); else npSync(); }, 15e3);
    // in the app the page is frozen while locked, so the app keeps the timer too
    if (NATIVE) native.call('audio.sleep', { secs: m * 60, endOfTrack: false }).catch(() => {});
    toast(m ? `Sleep timer: ${m} min` : 'Sleep timer off');
  }
  npSync(); updateVideoUI();
  if ($('#dlg-queue')?.open) renderQueueDialog();
  syncNativeAudioQueue();
}
// in the app the app's timer has already paused (and the listener may have resumed since): only clear the page's
function sleepNow() {
  NP.sleepAt = 0; NP.sleepMins = 0; clearInterval(NP.sleepTimer); NP.sleepTimer = 0;
  if (!NATIVE) P.el.pause();
  npSync(); updateVideoUI();
  if ($('#dlg-queue')?.open) renderQueueDialog();
  syncNativeAudioQueue();
}
function npFlash(right, text) {
  const f = $(right ? '#np-flash-r' : '#np-flash-l'); f.textContent = text;
  f.classList.add('on'); clearTimeout(f._t); f._t = setTimeout(() => f.classList.remove('on'), 450);
}

function npInit() {
  $('#np-art').insertAdjacentHTML('afterbegin', ic('headphones')); // shows when the episode has no artwork
  $('#np-back').innerHTML = ic('rew') + '<small>15</small>';
  $('#np-fwd').innerHTML = ic('fwd') + '<small>30</small>';
  $('#np-close').onclick = () => npHide();
  $('#np-notes').onclick = () => npHide(showEpisode);
  $('#np-play').onclick = () => togglePlay(P.id);
  $('#np-back').onclick = () => skip(-15);
  $('#np-fwd').onclick = () => skip(30);
  $('#np-ad').onclick = adSkip;
  $('#np-undo').onclick = adUndo;
  $('#np-speed').onclick = cycleSpeed;
  $('#np-sleep').onclick = cycleSleep;
  $('#np-chapbtn').onclick = () => { $('#np-stage').classList.toggle('chaps'); npSync(); $('#np-chaps .cur')?.scrollIntoView({ block: 'center' }); };
  if ($('#np-queue')) $('#np-queue').onclick = () => openQueueDialog('audio');
  $('#np-video').onclick = () => watchVideo(P.id);
  $('#np-next').onclick = playNextEpisode;
  $('#np-chaps').addEventListener('click', e => { const b = e.target.closest('[data-t]'); if (b) playEpisode(P.id, { at: +b.dataset.t }); });

  // double-tap (and keep tapping) the left/right of the artwork: back 15 / ahead 30
  $('#np-art').addEventListener('click', e => {
    const r = e.currentTarget.getBoundingClientRect(), right = e.clientX > r.left + r.width / 2, now = Date.now(), tp = NP.taps;
    if (tp && tp.right === right && now - tp.at < 400) {
      tp.n++; tp.at = now; skip(right ? 30 : -15);
      npFlash(right, (right ? '+' : '−') + fmtTime(tp.n * (right ? 30 : 15)).replace(/^0:/, '') + (tp.n * (right ? 30 : 15) < 60 ? 's' : ''));
    } else NP.taps = { right, at: now, n: 0 };
  });

  // scrubber: grab anywhere; slide your finger up or down away from it to scrub finer
  const sc = $('#np-scrub');
  sc.addEventListener('pointerdown', e => {
    const d = npDur(); if (!d) return;
    sc.setPointerCapture(e.pointerId);
    const r = sc.getBoundingClientRect();
    NP.drag = { x: e.clientX, y: e.clientY, w: r.width, d, rate: 1, v: Math.min(d, Math.max(0, (e.clientX - r.left) / r.width * d)) };
    sc.classList.add('drag'); npTick();
  });
  sc.addEventListener('pointermove', e => {
    const g = NP.drag; if (!g) return;
    const off = Math.abs(e.clientY - g.y);
    g.rate = off < 60 ? 1 : off < 120 ? .5 : off < 180 ? .25 : .1;
    g.v = Math.min(g.d, Math.max(0, g.v + (e.clientX - g.x) / g.w * g.d * g.rate)); g.x = e.clientX;
    npTick();
  });
  const drop = e => { const g = NP.drag; if (!g) return; NP.drag = null; sc.classList.remove('drag'); if (e.type === 'pointerup') seekTo(g.v); npTick(); };
  sc.addEventListener('pointerup', drop); sc.addEventListener('pointercancel', drop);
  sc.addEventListener('keydown', e => {
    const d = { ArrowRight: 30, ArrowUp: 30, ArrowLeft: -15, ArrowDown: -15 }[e.key]; if (!d) return;
    e.preventDefault(); e.stopPropagation(); skip(d);
  });

  // swipe down on the top bar or the artwork to close
  const np = $('#np');
  for (const h of [$('#np-top'), $('#np-art')]) {
    let y0 = null;
    h.addEventListener('pointerdown', e => { if (e.pointerType !== 'mouse') { y0 = e.clientY; } });
    h.addEventListener('pointermove', e => {
      if (y0 == null) return;
      const dy = e.clientY - y0;
      if (dy > 8) { np.classList.add('dragging'); np.style.transform = `translateY(${dy}px)`; }
    });
    const up = e => {
      if (y0 == null) return;
      const dy = e.clientY - y0; y0 = null; np.classList.remove('dragging');
      if (e.type === 'pointerup' && dy > 110) npHide(); else np.style.transform = '';
    };
    h.addEventListener('pointerup', up); h.addEventListener('pointercancel', up);
  }
}

/* ---------- video queue ---------- */
// This video, then the unread videos after it in the list as it's shown (used by ytNextItem & Queue in YouTube).
function tvQueueFrom(id) {
  const ids = [id];
  const seenVid = new Set();
  const firstVid = pairRole(getItem(id)).vid;
  if (firstVid) seenVid.add(firstVid.id);
  for (const x of S.list.slice(S.list.indexOf(id) + 1)) {
    const a = getItem(x), v = pairRole(a).vid;
    if (v && !v.read && !isShort(v) && !seenVid.has(v.id)) { seenVid.add(v.id); ids.push(x); }
    if (ids.length >= 25) break;
  }
  return ids;
}

async function refreshFeed(feed) {
  if (feed.home) return refreshHome().catch(e => { HOME.error = e.message; return 0; }); // never counts as a failed feed
  // YouTube's feed server answers a share of requests with a spurious 404/500; a retry usually works
  const yt = YT_FEED_RE.test(feed.url);
  let result;
  for (let i = 0; ; i++) {
    try { result = await fetchText(feed.url, t => parseFeed(t, feed.url)); break; }
    catch (e) { if (!yt || i >= 3 || !/^HTTP (404|5\d\d)/.test(e.message)) throw e; await new Promise(res => setTimeout(res, 1500 * 2 ** i)); }
  }
  feed.error = ''; feed.lastFetched = Date.now();
  if (!feed.title && result.title) feed.title = result.title;
  if (!feed.siteUrl && result.link) { feed.siteUrl = result.link; invalidateDups(); }
  return mergeItems(feed, result.items);
}

// Feeds asked for while a refresh is running ("Try again", "Refresh this feed", an import, a new subscription's
// follow-up) wait here, by id, with when they were asked for. When the refresh ends they run, all together, except
// those it fetched after they were asked for. The promise refreshAll returned for them settles when that run ends.
let refreshNext = null; // { ids: Map(id → asked at), quiet, done: Promise, settle }
function refreshLater(feeds, quiet) {
  if (!refreshNext) { let settle; const done = new Promise(r => (settle = r)); refreshNext = { ids: new Map(), quiet: true, done, settle }; }
  const now = Date.now();
  for (const f of feeds) if (!refreshNext.ids.has(f.id)) refreshNext.ids.set(f.id, now);
  refreshNext.quiet &&= quiet;
  return refreshNext.done;
}
function refreshQueued() {
  const next = refreshNext; refreshNext = null;
  if (!next) return;
  const todo = S.feeds.filter(f => next.ids.has(f.id) && !(f.lastFetched >= next.ids.get(f.id)));
  setTimeout(() => next.settle(todo.length ? refreshAll(todo, { quiet: next.quiet }).catch(() => {}) : undefined));
}
async function refreshAll(feeds = S.feeds, { quiet = false } = {}) {
  if (feeds === S.feeds && homeOn()) feeds = [HOME, ...feeds];
  if (!feeds.length) return;
  if (S.refreshing) return refreshLater(feeds, quiet);
  if (navigator.onLine === false) { if (!quiet) toast("You're offline — showing saved articles"); return; }
  S.refreshing = true;
  const bar = $('#progress i');
  let done = 0, added = 0, failed = 0;
  // whatever goes wrong in here (a storage error, say), the refresh ends: S.refreshing stuck on would turn every
  // later refresh away and leave the spinner going until the app is relaunched
  try {
    $('#btn-refresh').classList.add('spin');
    bar.style.opacity = 1; bar.style.width = '4%';
    const queue = [...feeds];
    // the list and nav catch up as feeds come in, at most every 500 ms after the last render ends (#48); the full
    // render after the refresh has the rest
    const paint = () => { if (!paintTimer) paintTimer = setTimeout(() => { paintTimer = 0; scheduleRender(); }, Math.max(0, renderedAt + 500 - Date.now())); };
    const worker = async () => {
      while (queue.length) {
        const f = queue.shift();
        try { added += await refreshFeed(f); } catch (e) { f.error = e.message; failed++; }
        done++; bar.style.width = (4 + 96 * done / feeds.length) + '%';
        paint();
      }
    };
    await Promise.all(Array.from({ length: 5 }, worker));
    prune(); saveFeeds(); flush();
  } finally {
    clearTimeout(paintTimer); paintTimer = 0;
    S.refreshing = false; S.lastRefresh = Date.now();
    $('#btn-refresh').classList.remove('spin');
    setTimeout(() => { bar.style.opacity = 0; setTimeout(() => (bar.style.width = 0), 400); }, 300);
    refreshQueued();
  }
  inFrame(() => { renderNav(); renderList({ bg: true }); if (!S.selectedId) renderReader(); });
  if (S.selectedId) { updateReaderBar(); if (added > 0) { updateVideoUI(); doctorSync(true); } }
  curate();
  if (!quiet) toast((added ? `${added} new article${added === 1 ? '' : 's'}` : 'All caught up') + (failed ? ` · ${failed} feed${failed === 1 ? '' : 's'} failed` : ''));
  offerOld();
}
// A new install of the iPhone app (nothing moved over from before) fills up with every article its feeds still list:
// once the first feeds have loaded, offer to mark everything from before today as read.
function offerOld() {
  // (none loaded yet, as on a first launch with no network: the offer waits for a refresh that brings some)
  if (!localStorage.getItem('feedme.offerOld') || !S.feeds.length || !S.articles.size) return;
  localStorage.removeItem('feedme.offerOld');
  const today = new Date().setHours(0, 0, 0, 0);
  const old = [...S.articles.values()].filter(a => !a.read && !a.home && (a.date || 0) < today);
  if (old.length >= 10) toast(`Mark ${old.length} articles from before today as read?`, 'Mark read', () => markRead(old));
}

function prune() {
  const cutoff = Date.now() - S.settings.keepDays * 864e5, dels = [];
  for (const a of S.articles.values()) {
    if (a.starred || a.id === S.selectedId || a.id === P.id || (a.pos && !a.done)) continue;
    // lastSeen is written at most daily while a feed still lists the article (mergeItems): a day's grace
    if (!S.feedMap.has(a.feedId) || (a.lastSeen < cutoff - 864e5 && a.date < cutoff)) dels.push(a.id);
  }
  dels.forEach(id => S.articles.delete(id));
  if (dels.length) invalidateDups();
  DB.write([], dels);
}

function looksLikeUrl(raw) {
  const s = (raw || '').trim();
  if (!s || /\s/.test(s)) return false;
  if (/^https?:\/\//i.test(s)) return true;
  if (/^@[\w.-]+@[\w.-]+\.[a-z]{2,}$/i.test(s)) return true; // Mastodon @user@instance
  if (/^(?:www\.|m\.|old\.)?(?:youtube\.com|youtu\.be|podcasts\.apple\.com|itunes\.apple\.com|reddit\.com|github\.com|[\w-]+\.substack\.com)(?:[/?#]|$)/i.test(s)) return true;
  if (/^localhost(?::\d+)?(?:[/?#]|$)/i.test(s) || /^\d{1,3}(?:\.\d{1,3}){3}(?::\d+)?(?:[/?#]|$)/.test(s)) return true;
  // Require an alphabetic or punycode TLD (avoids treating "2.0" or "Node.js" as bare URLs; note .js is not a TLD)
  const m = s.match(/^(?:[a-z0-9](?:[a-z0-9-]*[a-z0-9])?\.)+([a-z]{2,}|xn--[a-z0-9-]+)(?::\d+)?(?:[/?#]|$)/i);
  if (!m) return false;
  const tld = m[1].toLowerCase();
  if (['js', 'ts', 'py', 'rb', 'rs', 'go', 'cpp', 'hpp', 'css', 'jpg', 'png', 'mp3', 'mp4'].includes(tld) && !s.includes('/')) return false;
  return true;
}
function isPublicYtPlaylist(list) {
  if (!list) return false;
  const up = list.toUpperCase();
  return up !== 'WL' && up !== 'LL' && !up.startsWith('RD') && !up.startsWith('LM');
}
// Turns YouTube channel/handle/playlist/video, Substack, Apple Podcasts, Reddit, and GitHub URLs into their feed URL (null = not special).
async function resolveSpecial(url) {
  let u; try { u = new URL(url); } catch { return null; }
  const h = u.hostname.replace(/^(www|m|music|old)\./, ''), path = u.pathname;
  const yt = q => 'https://www.youtube.com/feeds/videos.xml?' + q;
  if (h === 'youtube.com' || h === 'youtu.be') {
    if (path.startsWith('/feeds/')) return null;
    const list = u.searchParams.get('list');
    if (path === '/playlist' && list) return yt('playlist_id=' + encodeURIComponent(list));
    const m = path.match(/^\/channel\/(UC[\w-]{22})/);
    if (m) return yt('channel_id=' + m[1]);
    // Public playlists map directly (skipping auto-generated Mix RD…/WL/LL so videos inside a Mix resolve to their
    // channel); videos use YouTube's official public oEmbed API + <link rel="alternate"> feed autodiscovery.
    if (isPublicYtPlaylist(list)) return yt('playlist_id=' + encodeURIComponent(list));
    const resolved = await pairResolveYtChannel(url).catch(() => null);
    if (resolved?.feedUrl) return resolved.feedUrl;
    if (ytId(url) || h === 'youtu.be') throw new Error("Couldn't find the channel for that video. Try pasting the channel's page (youtube.com/@name) instead.");
    throw new Error("YouTube didn't offer a feed for that page. Try the channel's address (youtube.com/@name).");
  }
  if (h === 'substack.com' || h === 'open.substack.com') {
    const m = path.match(/^\/pub\/([\w-]+)/);
    if (m) return `https://${m[1]}.substack.com/feed`;
    if (/^\/@[\w.-]+/.test(path)) throw new Error("Paste the publication's own address (name.substack.com) or one of its posts.");
    return null;
  }
  if (h === 'podcasts.apple.com' || h === 'itunes.apple.com') {
    const id = path.match(/\/id(\d+)/)?.[1];
    if (!id) return null;
    const j = await fetchText(`https://itunes.apple.com/lookup?id=${id}&entity=podcast`, t => JSON.parse(t));
    const feedUrl = j.results?.find(r => r.feedUrl)?.feedUrl;
    if (!feedUrl) throw new Error("Apple doesn't list a public feed for that podcast");
    return feedUrl;
  }
  if (h === 'open.spotify.com') throw new Error("Spotify doesn't publish podcast feeds. Search for the show by name above instead.");
  if (h === 'reddit.com') {
    const m = path.match(/^\/r\/([\w-]+)\/?$/);
    if (m) return `https://www.reddit.com/r/${m[1]}/.rss`;
  }
  if (h === 'github.com') {
    const m = path.match(/^\/([\w.-]+)\/([\w.-]+)(?:\/releases)?\/?$/);
    if (m && !['topics', 'orgs', 'sponsors', 'features', 'marketplace', 'explore', 'settings', 'notifications'].includes(m[1].toLowerCase())) {
      return `https://github.com/${m[1]}/${m[2]}/releases.atom`;
    }
  }
  const m = h.match(/^([\w-]+)\.substack\.com$/);
  if (m && path !== '/feed') return `https://${m[1]}.substack.com/feed`;
  return null;
}

function alreadySubscribed(url) {
  const norm = pairNormFeedUrl(url);
  const cid = YT_CHANNEL_FEED_RE.exec(url)?.[1];
  return S.feeds.some(f => f.url === url || pairNormFeedUrl(f.url) === norm || (cid && ytChan(f) === cid));
}

// Finds the feed behind what was typed (a feed, a page that names its feed, or an address resolveSpecial knows)
// without subscribing, so Add can show it first: { url, parsed }, or { multiple } when a site offers several.
async function discoverFeed(input, { pickMultiple = false } = {}) {
  let url = input.trim();
  const masto = url.match(/^@([\w.-]+)@([\w.-]+\.[a-z]{2,})$/i);
  if (masto) url = `https://${masto[2]}/@${masto[1]}.rss`;
  else if (!/^https?:\/\//i.test(url)) url = 'https://' + url.replace(/^\/+/, '');
  url = (await resolveSpecial(url)) || url;
  if (alreadySubscribed(url)) throw new Error("You're already subscribed to that feed");
  const text = await fetchText(url);
  let parsed = null;
  try { parsed = parseFeed(text, url); } catch {}
  if (!parsed) {
    const doc = new DOMParser().parseFromString(text, 'text/html');
    const seen = new Set();
    let altLinks = $$('link[rel~="alternate"]', doc)
      .filter(l => FEED_MIME_RE.test((l.getAttribute('type') || '').trim()) && l.getAttribute('href'))
      .map(l => ({ url: absUrl(l.getAttribute('href'), url), title: (l.getAttribute('title') || '').trim(), type: l.getAttribute('type') || '' }))
      .filter(c => safeUrl(c.url) && !seen.has(pairNormFeedUrl(c.url)) && seen.add(pairNormFeedUrl(c.url)));
    const primary = altLinks.filter(c => !/comments?\/feed/i.test(c.url) && !/\bcomments?\b/i.test(c.title));
    if (primary.length) altLinks = primary;
    // Offer a multi-feed picker only when the site advertises genuinely distinct feeds (not just RSS + Atom mirrors).
    if (pickMultiple && altLinks.length > 1) {
      const stripFmt = s => s.toLowerCase().replace(/\b(rss|atom|xml|json|feed|2\.0|1\.0)\b/g, '').replace(/[^a-z0-9]+/g, ' ').trim();
      const distinctTitles = new Set(altLinks.map(c => stripFmt(c.title)).filter(Boolean));
      if (distinctTitles.size > 1 || altLinks.length > 2) {
        return { multiple: altLinks.map(c => ({ name: c.title || host(c.url), url: c.url, own: false })) };
      }
    }
    let cands = altLinks.map(c => c.url);
    if (!cands.length) cands = ['/feed', '/rss', '/feed.xml', '/rss.xml', '/atom.xml', '/index.xml', '/feed/'].map(p => absUrl(p, url));
    for (const c of [...new Set(cands)]) {
      try { parsed = await fetchText(c, t => parseFeed(t, c)); url = c; break; } catch {}
    }
  }
  if (!parsed) throw new Error("Couldn't find a feed at that address");
  if (alreadySubscribed(url)) throw new Error("You're already subscribed to that feed");
  // in the app an http address that worked was fetched over https (fetchText): keep the address that works
  if (APP_FETCH && toHttps(url) !== url) { url = toHttps(url); if (alreadySubscribed(url)) throw new Error("You're already subscribed to that feed"); }
  return { url, parsed };
}
function subscribeFound({ url, parsed }, folder) {
  if (alreadySubscribed(url)) throw new Error("You're already subscribed to that feed"); // (added meanwhile)
  const feed = { id: hash(url), url, title: parsed.title || host(url), siteUrl: parsed.link || new URL(url).origin, folder: (folder || '').trim(), lastFetched: Date.now(), error: '' };
  S.feeds.push(feed); saveFeeds();
  const n = mergeItems(feed, parsed.items); flush();
  return { feed, n };
}
async function discoverAndAdd(input, folder, opts) {
  const r = await discoverFeed(input, opts);
  return r.multiple ? r : subscribeFound(r, folder);
}

function removeFeed(id) {
  const f = S.feedMap.get(id); if (!f || f.home) return;
  const now = Date.now();
  for (const x of S.feeds) {
    if (x.pair === id) { x.pair = ''; x.pat = x.at = now; }
    if (x.sitePair === id) { delete x.sitePair; x.ft = { ...x.ft, sitePair: now }; x.at = now; }
  }
  PAIR.cache.delete(id);
  S.feeds = S.feeds.filter(x => x.id !== id); saveFeeds();
  const dels = [];
  for (const a of S.articles.values()) if (a.feedId === id && !a.starred) dels.push(a.id);
  dels.forEach(d => S.articles.delete(d)); if (dels.length) invalidateDups(); DB.write([], dels);
  if (S.view.type === 'feed' && S.view.id === id) setView({ type: 'all' });
  if (S.selectedId && !getItem(S.selectedId)) S.selectedId = null;
  render();
}
function removeFeedWithUndo(id) {
  const f = S.feedMap.get(id); if (!f || f.home) return;
  const idx = S.feeds.findIndex(x => x.id === id);
  const snapFeed = { ...f };
  const partnerId = f.pair || '';
  const sitePairIds = S.feeds.filter(x => x.sitePair === id).map(x => x.id);
  const snapArts = [...S.articles.values()].filter(a => a.feedId === id && !a.starred).map(a => ({ ...a }));
  const prevView = { ...S.view };
  removeFeed(id);
  toast(`Unsubscribed from ${snapFeed.title}`, 'Undo', () => {
    if (S.feedMap.has(snapFeed.id)) return;
    const now = Date.now();
    const restored = { ...snapFeed };
    const partner = partnerId && S.feedMap.get(partnerId);
    if (partner && !partner.pair) { partner.pair = restored.id; partner.pat = partner.at = now; }
    else restored.pair = '';
    if (restored.sitePair && !S.feedMap.has(restored.sitePair)) delete restored.sitePair;
    for (const mid of sitePairIds) {
      const mf = S.feedMap.get(mid);
      if (mf && !mf.sitePair) { mf.sitePair = restored.id; mf.ft = { ...mf.ft, sitePair: now }; mf.at = now; }
    }
    S.feeds.splice(Math.min(Math.max(idx, 0), S.feeds.length), 0, restored);
    for (const a of snapArts) if (!S.articles.has(a.id)) S.articles.set(a.id, a);
    if (snapArts.length) invalidateDups();
    DB.write(snapArts, []);
    saveFeeds();
    if (prevView.type === 'feed' && prevView.id === restored.id) S.view = prevView;
    render();
    if ($('#dlg-manage').open) renderManage();
    announce(`${restored.title} is back`);
  });
}

/* ---------- OPML ---------- */
// Overcast (overcast.fm/account → export): podcasts sit under a "feeds" outline, and the "All data" export nests each
// podcast's episodes with played / progress / userDeleted. Its unsubscribed podcasts (no subscribed="1") are skipped,
// and what was played comes along: it's remembered by enclosure URL and applied as episodes arrive.
const MARKS_KEY = 'feedme.podmarks';
const loadMarks = () => { try { return JSON.parse(localStorage.getItem(MARKS_KEY) || '{}'); } catch { return {}; } };
let podMarks = null;
const markKey = u => (u || '').replace(/^https?:\/\//, '').split('?')[0];
function applyMark(a) {
  if (!a.audio) return false;
  podMarks ||= loadMarks();
  const m = podMarks[markKey(a.audio)]; if (!m) return false;
  if (m.p) { if (!a.done) { a.done = true; a.read = true; a.pos = 0; return true; } }
  else if (m.d) { if (!a.read) { a.read = true; return true; } }
  else if (m.pos && !a.pos) { a.pos = m.pos; return true; }
  return false;
}
function importOPML(text) {
  const doc = new DOMParser().parseFromString(text, 'application/xml');
  if (doc.querySelector('parsererror') || !doc.querySelector('body')) throw new Error("That doesn't look like an OPML file");
  const overcast = !!doc.querySelector('outline[overcastId]') || /overcast/i.test(doc.querySelector('head > title')?.textContent || '');
  const subsMarked = overcast && !!doc.querySelector('outline[subscribed]');
  let added = 0, marks = 0;
  const since = Date.now() - 400 * 864e5;
  podMarks ||= loadMarks();
  const walk = (el, folder) => {
    for (const o of el.children) {
      if (o.localName !== 'outline') continue;
      const xml = safeUrl(o.getAttribute('xmlUrl') || o.getAttribute('xmlurl') || '');
      const name = (o.getAttribute('title') || o.getAttribute('text') || '').trim();
      if (xml) {
        if (overcast) for (const e of o.querySelectorAll('outline[type="podcast-episode"]')) {
          const u = safeUrl(e.getAttribute('enclosureUrl') || ''), at = Date.parse(e.getAttribute('pubDate') || '') || 0;
          if (!u || at < since) continue;
          const m = { p: e.getAttribute('played') === '1' ? 1 : 0, d: e.getAttribute('userDeleted') === '1' ? 1 : 0, pos: Math.floor(+e.getAttribute('progress') || 0) };
          if (m.p || m.d || m.pos) { podMarks[markKey(u)] = m; marks++; }
        }
        if (subsMarked && o.getAttribute('subscribed') !== '1') continue;
        if (S.feeds.some(f => f.url === xml)) continue;
        S.feeds.push({ id: hash(xml), url: xml, title: name || host(xml), siteUrl: safeUrl(o.getAttribute('htmlUrl') || ''), folder: overcast ? 'Podcasts' : folder || '', error: '' });
        added++;
      } else walk(o, overcast ? '' : name || folder);
    }
  };
  walk(doc.querySelector('body'), '');
  saveFeeds();
  if (marks) {
    lsSet(MARKS_KEY, podMarks);
    for (const a of S.articles.values()) if (applyMark(a)) { markDirty(a); }
  }
  importOPML.last = { overcast, marks };
  return added;
}
function exportOPML() {
  const line = (f, ind) => `${ind}<outline type="rss" text="${esc(f.title)}" title="${esc(f.title)}" xmlUrl="${esc(f.url)}" htmlUrl="${esc(f.siteUrl || '')}"/>`;
  let x = `<?xml version="1.0" encoding="UTF-8"?>\n<opml version="2.0">\n  <head>\n    <title>Feed Me subscriptions</title>\n    <dateCreated>${new Date().toUTCString()}</dateCreated>\n  </head>\n  <body>\n`;
  for (const [folder, feeds] of groupFeeds()) {
    if (!folder) { feeds.forEach(f => (x += line(f, '    ') + '\n')); continue; }
    x += `    <outline text="${esc(folder)}" title="${esc(folder)}">\n` + feeds.map(f => line(f, '      ')).join('\n') + '\n    </outline>\n';
  }
  x += '  </body>\n</opml>\n';
  const a = document.createElement('a');
  a.href = URL.createObjectURL(new Blob([x], { type: 'text/x-opml' }));
  a.download = `feed-me-${new Date().toISOString().slice(0, 10)}.opml`;
  a.click(); setTimeout(() => URL.revokeObjectURL(a.href), 2000);
}
// Google Takeout → YouTube → subscriptions/subscriptions.csv: "Channel Id,Channel Url,Channel Title"
function parseCSV(text) {
  const rows = []; let row = [], cell = '', q = false;
  for (let i = 0; i < text.length; i++) {
    const c = text[i];
    if (q) { if (c === '"') { if (text[i + 1] === '"') { cell += '"'; i++; } else q = false; } else cell += c; }
    else if (c === '"') q = true;
    else if (c === ',') { row.push(cell); cell = ''; }
    else if (c === '\n' || c === '\r') { if (c === '\r' && text[i + 1] === '\n') i++; row.push(cell); rows.push(row); row = []; cell = ''; }
    else cell += c;
  }
  if (cell || row.length) { row.push(cell); rows.push(row); }
  return rows.filter(r => r.some(x => x.trim()));
}
function importYouTubeCSV(text) {
  const [head, ...rows] = parseCSV(text);
  const col = head.findIndex(h => /channel\s*id/i.test(h)), tcol = head.findIndex(h => /title/i.test(h));
  if (col < 0) throw new Error("That CSV doesn't have a Channel Id column");
  let added = 0;
  for (const r of rows) {
    const id = (r[col] || '').trim();
    if (!/^UC[\w-]{22}$/.test(id)) continue;
    const url = 'https://www.youtube.com/feeds/videos.xml?channel_id=' + id;
    if (S.feeds.some(f => f.url === url)) continue;
    S.feeds.push({ id: hash(url), url, title: (r[tcol] || '').trim() || 'YouTube channel', siteUrl: 'https://www.youtube.com/channel/' + id, folder: 'YouTube', error: '' });
    added++;
  }
  saveFeeds();
  return added;
}
function handleOpmlText(text) {
  try {
    const n = /^\uFEFF?\s*"?channel\s*id"?\s*,/i.test(text) ? importYouTubeCSV(text) : importOPML(text);
    render();
    if ($('#dlg-manage').open) renderManage();
    const oc = importOPML.last?.overcast; importOPML.last = null;
    toast(n ? `Imported ${n} ${oc ? 'podcast' : 'feed'}${n === 1 ? '' : 's'}${oc ? ' from Overcast' : ''}` : `No new ${oc ? 'podcasts' : 'feeds'} in that file`);
    if (n) refreshAll(S.feeds.filter(f => !f.lastFetched), { quiet: true });
  } catch (e) { toast(e.message); }
}
function pickOpml() { $('#file-opml').value = ''; $('#file-opml').click(); }

/* ---------- views ---------- */
function groupFeeds() {
  const m = new Map();
  for (const f of S.feeds) { const k = f.folder || ''; if (!m.has(k)) m.set(k, []); m.get(k).push(f); }
  // folders first (in subscription order), loose feeds last
  const loose = m.get(''); m.delete('');
  if (loose) m.set('', loose);
  return m;
}
function viewTitle(v = S.view) {
  if (v.type === 'all') return 'All';
  if (v.type === 'today') return 'Last 24 hours';
  if (v.type === 'starred') return 'Starred';
  if (v.type === 'shows') return 'Shows';
  if (v.type === 'video') return 'Videos';
  if (v.type === 'audio') return 'Podcasts';
  if (v.type === 'folder') return v.name;
  if (v.type === 'feed') return S.feedMap.get(v.id)?.title || 'Feed';
  return '';
}
function inView(a, v = S.view) {
  const f = S.feedMap.get(a.feedId);
  if (!f && !(v.type === 'starred' && a.starred)) return false;
  switch (v.type) {
    case 'feed': return a.feedId === v.id;
    case 'folder': return (f.folder || '') === v.name;
    case 'starred': return a.starred;
    case 'today': return a.date >= Date.now() - 864e5;
    case 'video': return !!a.video || !!a.mediaVideo;
    case 'audio': return !!a.audio && !a.mediaVideo;
    default: return true;
  }
}
const prioView = () => ['all', 'today', 'folder', 'feed', 'video', 'audio'].includes(S.view.type);
function isPrio(a) {
  if (!a || a.virtVideo) return false;
  const f = S.feedMap.get(a.feedId);
  if (f?.priority) return true;
  if (['all', 'today', 'folder'].includes(S.view.type)) {
    const pid = PAIR.byId.get(a.id), p = pid && S.articles.get(pid);
    if (p && S.feedMap.get(p.feedId)?.priority) return true;
  }
  return false;
}
// Unread items from priority feeds lead ahead of normal sort; S.sticky keeps just-read ones in place until
// sticky clears (view/filter change or mark-all), matching unreadOnly above so rows don't jump mid-scroll.
const isPinned = a => prioView() && isPrio(a) && (!a.read || S.sticky.has(a.id));
function visibleArticles() {
  if (S.view.type === 'shows') return [];
  const q = S.query.toLowerCase().trim();
  const unreadOnly = S.settings.filter === 'unread' && S.view.type !== 'starred';
  const scopedMode = S.view.type !== 'feed';
  const audHub = audioHubActive();
  const vidHub = videoHubActive();
  const arr = [];
  for (const a of S.articles.values()) {
    if (!inView(a)) continue;
    if (scopedMode && !inMode(a, S.mode)) continue;
    if (unreadOnly && a.read && !S.sticky.has(a.id)) continue;
    if (audHub) {
      if (S.hubShow && a.feedId !== S.hubShow) continue;
      if (!hubAudioDurMatch(a, S.audioFilter)) continue;
    } else if (vidHub) {
      if (S.hubShow && a.feedId !== S.hubShow) continue;
      if (!hubVideoSrcMatch(a, S.videoFilter)) continue;
    }
    if (q && !(a.title + ' ' + a.text + ' ' + a.author + ' ' + (S.feedMap.get(a.feedId)?.title || '')).toLowerCase().includes(q)) continue;
    arr.push(a);
  }
  if (vidHub && ['all', 'today', 'folder'].includes(S.view.type)) {
    for (const v of articleVideos()) {
      if (!vytInScope(v, S.view)) continue;
      if (unreadOnly && v.read && !S.sticky.has(v.id)) continue;
      if (S.hubShow) continue;
      if (!hubVideoSrcMatch(v, S.videoFilter)) continue;
      const viaTitle = S.feedMap.get(v.viaFeedId)?.title || '';
      if (q && !(v.title + ' ' + v.author + ' ' + viaTitle).toLowerCase().includes(q)) continue;
      arr.push(v);
    }
  }
  // In combined 'All' mode, deduplicate Tier-1 equivalent forms (vid beats pod beats art when both appear).
  // Never hide a paired article in 'articles' mode or a paired podcast in 'audio' mode.
  if (scopedMode && S.mode === 'all' && ['all', 'today', 'folder', 'starred'].includes(S.view.type)) {
    ensureLinks();
    const present = new Set(arr.map(a => a.id));
    for (let i = arr.length - 1; i >= 0; i--) {
      const a = arr[i];
      const eq = equivOf(a);
      const vidPresent = eq.vid && eq.vid.id !== a.id && present.has(eq.vid.id);
      const podPresent = eq.pod && eq.pod.id !== a.id && present.has(eq.pod.id);
      const k = itemKind(a);
      if (k === 'audio' && vidPresent) {
        if (S.view.type === 'starred' && a.starred && !eq.vid.starred) continue;
        arr.splice(i, 1);
      } else if (k === 'article' && (vidPresent || podPresent)) {
        const starWinner = (vidPresent && eq.vid.starred) || (podPresent && eq.pod.starred);
        if (S.view.type === 'starred' && a.starred && !starWinner) continue;
        arr.splice(i, 1);
      }
    }
  }
  if (S.view.type !== 'feed') dropCrossDups(arr); // the same story in two feeds: one row
  const dir = S.settings.sort === 'oldest' ? 1 : -1;
  const pin = prioView();
  arr.sort((a, b) => {
    if (pin) {
      const pa = isPinned(a), pb = isPinned(b);
      if (pa !== pb) return pa ? -1 : 1;
    }
    return dir * (a.date - b.date) || (a.id < b.id ? -1 : 1);
  });
  return arr;
}
function ytClearActive(save = true) {
  ytCancelCountdown();
  ytClearReuse();
  const cur = getItem(S.selectedId);
  if (cur && pairRole(cur).vid) {
    if (save) ytSavePos(cur, true);
    ytSend('pause');
  }
  YTW.run = null; clearTimeout(YTW.runTimer);
  clearTimeout(YTW.handoffRetryTimer); YTW.handoffRetryTimer = 0;
  clearTimeout(YTW.handoffVerifyTimer); YTW.handoffVerifyTimer = 0;
  YTW.handoffReturn = null; YTW.bgHandoff = false;
  ytDoctorStop(); ytYield(false);
}
function setView(v) {
  ytClearActive(true);
  if (v.type === 'audio' || v.type === 'podcasts') {
    v = { type: 'all' }; S.mode = S.settings.mode = 'audio';
  } else if (v.type === 'video') {
    v = { type: 'all' }; S.mode = S.settings.mode = 'video';
  } else if (v.type === 'shows') {
    v = { type: 'all' }; S.mode = S.settings.mode = counts().hasAudio ? 'audio' : 'video';
  } else if (v.type === 'articles') {
    v = { type: 'all' }; S.mode = S.settings.mode = 'articles';
  } else if (v.type === 'folder') {
    S.mode = S.settings.mode = autoModeForFolder(v.name);
  }
  S.hubShow = '';
  S.view = v; S.sticky.clear(); S.collapsedGroups.clear(); S.listLimit = 200; S.selectedId = null;
  document.body.classList.remove('shows-view');
  saveSettings(); closeDrawer();
  renderNav(); renderList({ top: true }); renderReader();
  savePlace();
}
const viewOf = b => b.dataset.view === 'feed' ? { type: 'feed', id: b.dataset.id } : b.dataset.view === 'folder' ? { type: 'folder', name: b.dataset.name } : { type: b.dataset.view };
function setFilter(f) { S.settings.filter = f; S.sticky.clear(); saveSettings(); renderNav(); renderList(); }

/* layout & grouping: compact rows by default (an older install's 'auto' still means cards on a phone); group by day,
   feed, folder or not at all */
const layoutMode = () => S.settings.layout === 'auto' ? (isPhone() ? 'cards' : 'compact') : S.settings.layout;
function toggleLayout(to = layoutMode() === 'cards' ? 'compact' : 'cards') {
  if (to === layoutMode()) return;
  haptic('selection'); setSetting('layout', to);
  announce(to === 'cards' ? 'Showing cards' : 'Showing list');
}
function groupMode() {
  const g = S.settings.groupBy, t = S.view.type;
  if (t === 'feed' && g !== 'none') return 'day';
  if (t === 'folder' && g === 'folder') return 'feed';
  return g;
}
function groupArticles(arr, g) {
  if (g === 'none') return [{ key: 'all', type: 'none', items: arr }];
  const m = new Map(), prio = [];
  const pin = prioView();
  for (const a of arr) {
    if (pin && isPinned(a)) { prio.push(a); continue; }
    let key, grp;
    if (g === 'feed') { key = 'f:' + a.feedId; grp = { type: 'feed', id: a.feedId }; }
    else if (g === 'folder') { const n = S.feedMap.get(a.feedId)?.folder || ''; key = 'o:' + n; grp = { type: 'folder', name: n }; }
    else { const l = dayLabel(a.date); key = 'd:' + l; grp = { type: 'day', label: l }; }
    if (!m.has(key)) m.set(key, { key, ...grp, items: [] });
    m.get(key).items.push(a);
  }
  const out = [...m.values()];
  if (prio.length) out.unshift({ key: 'p:priority', type: 'priority', items: prio });
  return out;
}

/* ---------- rendering ---------- */
// Swap in new markup without rebuilding what didn't change: children whose HTML is identical keep their
// DOM node, so images don't reload and nothing flickers. Only changed/new children are created.
const tplEl = document.createElement('template');
function patchHTML(parent, html) {
  const had = parent.contains(document.activeElement) && document.activeElement.closest('[data-id]')?.dataset.id;
  tplEl.innerHTML = html;
  const next = [...tplEl.content.children];
  const pool = new Map();
  for (const el of parent.children) if (el._h !== undefined) { const l = pool.get(el._h); l ? l.push(el) : pool.set(el._h, [el]); }
  const nodes = next.map(n => { const k = n.outerHTML, old = pool.get(k)?.shift(); if (old) return old; n._h = k; return n; });
  nodes.forEach((n, i) => { const at = parent.children[i]; if (at !== n) parent.insertBefore(n, at || null); });
  while (parent.children.length > nodes.length) parent.lastElementChild.remove();
  tplEl.innerHTML = '';
  if (had && !parent.contains(document.activeElement)) $(`[data-id="${CSS.escape(had)}"] > .inner`, parent)?.focus({ preventScroll: true });
}

/* place keeping: the list only moves when you move it */
// the articles on screen, top first, with their offset from the top of the list
function listAnchors() {
  const ul = $('#list'), top = ul.getBoundingClientRect().top, bottom = top + ul.clientHeight, out = [];
  for (const el of ul.querySelectorAll('.item[data-id]')) {
    const r = el.getBoundingClientRect();
    if (r.bottom <= top + 1) continue;
    if (r.top >= bottom) break;
    out.push({ id: el.dataset.id, off: r.top - top });
    if (out.length >= 8) break;
  }
  return out;
}
function restoreAnchor(anchors) {
  const ul = $('#list'), top = ul.getBoundingClientRect().top;
  for (const a of anchors) {
    const el = ul.querySelector(`.item[data-id="${CSS.escape(a.id)}"]`);
    if (!el) continue;
    ul.scrollTop += el.getBoundingClientRect().top - top - a.off;
    return a.id;
  }
  return null;
}
const viewKey = (v = S.view) => v.type === 'feed' ? 'feed:' + (v.id || '') : v.type + ':' + (v.name || '') + ':' + S.mode;
let placeTimer;
function savePlace() {
  if (!S.ready) return;
  const ul = $('#list');
  lsSet('feedme.place', {
    view: viewKey(), filter: S.settings.filter, top: ul.scrollTop, anchors: ul.scrollTop > 0 ? listAnchors() : [],
    sticky: [...S.sticky].slice(-300), limit: S.listLimit, t: Date.now(),
  });
}
const savePlaceSoon = () => { clearTimeout(placeTimer); placeTimer = setTimeout(savePlace, 250); };
function loadPlace() {
  let p; try { p = JSON.parse(localStorage.getItem('feedme.place') || 'null'); } catch {}
  if (!p || p.view !== viewKey() || p.filter !== S.settings.filter) return null;
  (p.sticky || []).forEach(id => S.articles.has(id) && S.sticky.add(id));
  S.listLimit = Math.max(S.listLimit, p.limit || 0);
  return p;
}

let newAbove = 0;
function showNewPill(n) {
  newAbove = n;
  const pill = $('#newpill');
  if (n > 0) { pill.innerHTML = ic('up') + `${n} new`; pill.style.top = ($('#list').offsetTop + 8) + 'px'; }
  pill.classList.toggle('show', n > 0);
}

/* seen this session: Mark all read never takes what you haven't had a chance to see, such as the "N new" a background
   refresh put above your place. An article counts as seen once half of it has been on screen, or if it was in the
   list when its view first showed this session (the first time the view had anything in it). */
const SEEN = new Set(), seenViews = new Set();
let seenIO;
function seenWatch(arr) {
  const k = viewKey();
  if (!seenViews.has(k)) { seenViews.add(k); arr.forEach(a => SEEN.add(a.id)); }
  if (seenIO === undefined) seenIO = window.IntersectionObserver ? new IntersectionObserver(es => es.forEach(e => {
    if (e.isIntersecting) { SEEN.add(e.target.dataset.id); seenIO.unobserve(e.target); }
  }), { root: $('#list'), threshold: 0.5 }) : null;
  if (!seenIO) return void arr.forEach(a => SEEN.add(a.id)); // no way to tell: the old behavior
  for (const el of $('#list').children) if (el.dataset.id && !SEEN.has(el.dataset.id)) seenIO.observe(el);
}

let renderQueued = false, renderedAt = 0, paintTimer = 0;
function scheduleRender() { if (renderQueued) return; renderQueued = true; requestAnimationFrame(() => { renderQueued = false; if (clearing) return void setTimeout(scheduleRender, 250); inFrame(() => { renderNav(); renderList({ bg: true }); }); renderedAt = Date.now(); }); }
function render() { inFrame(() => { renderNav(); renderList(); renderReader(); }); }
// counts() is worked out once for a render (nav, Shows, the empty reader), unless an article is written meanwhile (CM)
function inFrame(f) { CM.depth++; try { return f(); } finally { if (!--CM.depth) CM.c = null; } }
function counts() { return CM.depth ? (CM.c ||= countsNow()) : countsNow(); }
function countsNow() {
  ensurePairs();
  const byFeed = new Map(), byFolder = new Map();
  let total = 0, today = 0, starred = 0, video = 0, audio = 0, showUnread = 0, hasVideo = false, hasAudio = false, hasShow = false;
  const dayAgo = Date.now() - 864e5;
  for (const a of S.articles.values()) {
    if (a.starred) starred++;
    const feed = S.feedMap.get(a.feedId);
    if (!feed) continue;
    const isAud = !!a.audio && !a.mediaVideo;
    hasVideo ||= !!a.video || !!a.mediaVideo; hasAudio ||= isAud;
    hasShow ||= !!a.video || isAud;
    if (a.read) continue;
    const partnerVid = isAud ? (() => {
      const pid = PAIR.byId.get(a.id), v = pid && S.articles.get(pid);
      return v && !v.read && S.feedMap.has(v.feedId) ? v : null;
    })() : null;
    const shadow = crossShadow(a); // the same story unread in another feed: counted there
    if (!partnerVid && !shadow) total++;
    if (a.date >= dayAgo && !(shadow && crossShadow(a, o => o.date >= dayAgo)) && !(partnerVid && partnerVid.date >= dayAgo)) today++;
    if (a.video || a.mediaVideo) video++; if (isAud) audio++;
    if ((a.video || isAud) && !partnerVid) showUnread++;
    byFeed.set(a.feedId, (byFeed.get(a.feedId) || 0) + 1);
    if (feed.folder) {
      const sameFolderDup = (partnerVid && S.feedMap.get(partnerVid.feedId)?.folder === feed.folder) || (shadow && crossShadow(a, o => S.feedMap.get(o.feedId)?.folder === feed.folder));
      if (!sameFolderDup) byFolder.set(feed.folder, (byFolder.get(feed.folder) || 0) + 1);
    }
  }
  const hasShows = hasShow || S.feeds.some(f => YT_FEED_RE.test(f.url || ''));
  return { byFeed, byFolder, total, today, starred, video, audio, showUnread, hasVideo, hasAudio, hasShows };
}

function renderNav() {
  const c = counts(), v = S.view;
  const num = n => n ? `<span class="count">${n > 999 ? '999+' : n}${srText(' unread')}</span>` : '';
  const act = (t, k) => v.type === t && (k === undefined || v.id === k || v.name === k) ? ' active" aria-current="page' : '';
  let h = `
    <button class="nav-item${act('all')}" data-view="all">${ic('inbox')}<span class="name">All</span>${num(c.total)}</button>
    <button class="nav-item${act('today')}" data-view="today">${ic('sun')}<span class="name">Last 24 hours</span>${num(c.today)}</button>
    <button class="nav-item${act('starred')}" data-view="starred">${ic('star')}<span class="name">Starred</span>${c.starred ? `<span class="count">${c.starred}${srText(' starred')}</span>` : ''}</button>
    <div class="nav-head"><span class="nav-label">Subscriptions</span><span class="nav-acts"><button id="btn-manage" class="nav-act" title="Manage feeds" aria-label="Manage feeds">Manage</button><button id="btn-add" class="nav-act primary" title="Add a feed" aria-label="Add">${ic('plus')}Add</button></span></div>`;
  if (!S.feeds.length) h += `<p class="hint" style="padding:0 10px">No feeds yet. Tap Add above to get started.</p>`;
  const feedRow = (f, top) => {
    const n = c.byFeed.get(f.id) || 0;
    return `<button class="nav-item feed${top ? ' top' : ''}${act('feed', f.id)}" data-view="feed" data-id="${esc(f.id)}" title="${esc(f.title)}${f.error ? ' — ' + esc(f.error) : ''}">${favicon(f)}<span class="name">${esc(f.title)}</span>${f.error ? '<span class="err" title="' + esc(f.error) + '">!</span>' : ''}${num(n)}</button>`;
  };
  if (homeOn()) h += feedRow(HOME, true);
  for (const [folder, feeds] of groupFeeds()) {
    if (!folder) { h += feeds.map(f => feedRow(f, true)).join(''); continue; }
    const open = !S.settings.collapsed[folder];
    const n = c.byFolder.get(folder) || 0;
    h += `<div class="navf${open ? ' open' : ''}"><button class="chevbtn" data-toggle="${esc(folder)}" aria-expanded="${open}" aria-label="Feeds in ${esc(folder)}"><span class="chev">${ic('chev')}</span></button><button class="nav-item folder${act('folder', folder)}" data-view="folder" data-name="${esc(folder)}"><span class="name">${esc(folder)}</span>${srText(' folder')}${num(n)}</button></div>`;
    if (open) h += feeds.map(f => feedRow(f)).join('');
  }
  patchHTML($('#nav'), h);
  const h1 = $('#view-title'), title = viewTitle();
  h1.textContent = title; h1.removeAttribute('aria-label');
  // a narrow bar cuts "Last 24 hours" short: the short form reads better than an ellipsis
  if (v.type === 'today' && h1.scrollWidth > h1.clientWidth) { h1.textContent = 'Last 24h'; h1.setAttribute('aria-label', title); }
  document.title = c.total ? `(${c.total}) Feed Me` : 'Feed Me';
  widgetSnapshot();
  $$('.seg[aria-label=Filter] button').forEach(b => { b.classList.toggle('on', b.dataset.filter === S.settings.filter); b.setAttribute('aria-pressed', b.classList.contains('on')); });
  patchHTML($('#folders'), [...new Set(S.feeds.map(f => f.folder).filter(Boolean))].map(f => `<option value="${esc(f)}"></option>`).join(''));
  renderModeBar();
}

// v: 'row' (compact list), 'card', 'hero' (first card of a group)
function itemHtml(a, v = 'row') {
  const isVirt = !!a.virtVideo;
  const f = S.feedMap.get(isVirt ? a.viaFeedId : a.feedId);
  const { vid, pod } = pairRole(a);
  const paired = !isVirt && !!(vid && pod);
  const showSrc = S.view.type !== 'feed';
  const audHub = audioHubActive();
  const vidHub = videoHubActive();
  const hasActs = audHub || vidHub;
  const cls = `item ${v === 'hero' ? 'card hero' : v} ${a.read ? 'read' : 'unread'}${a.image ? '' : ' noimg'}${a.id === S.selectedId ? ' sel' : ''}${hasActs ? ' has-acts' : ''}`;
  const left = paired ? (epLeft(pod) || epLeft(vid)) : (a.audio || (a.video && (a.pos || a.done)) ? epLeft(a) : '');
  const metaLeft = left && (v === 'row' || !a.image) ? '&nbsp;' + left : ''; // cards show it on the artwork badge
  const kind = paired ? `<span class="kind paired" title="Video & podcast episode">${ic('play', 'fill')}${ic('headphones')}${metaLeft}</span>`
    : a.video ? `<span class="kind" title="Video">${ic('play', 'fill')}</span>`
    : a.audio ? `<span class="kind" title="Podcast episode">${ic('headphones')}${metaLeft}</span>` : '';
  const pinned = !isVirt && isPinned(a);
  const dlDone = audHub && !isVirt && typeof DL !== 'undefined' && DL.get(a.id)?.state === 'done';
  const cadTag = audHub && !isVirt ? (dlDone ? 'Downloaded' : isNarratedArticle(a) ? 'Narrated' : feedCadence(a.feedId) === 'daily' ? 'Daily' : '') : '';
  const relCount = vidHub && !isVirt ? refsOf(a).mentions.length : 0;
  const extraTag = cadTag ? `<span class="hub-tag">${cadTag}</span>` : relCount ? `<span class="hub-tag">${relCount} related</span>` : '';
  const srcLabel = isVirt ? `Via ${f?.title || 'article'}` : (showSrc ? f?.title || '' : a.author || f?.title || '');
  const meta = `<div class="meta">${showSrc ? favicon(f) : ''}<span class="src">${esc(srcLabel)}</span>${pinned ? `<span class="prio" title="Priority">${ic('pin', 'fill')}</span>` : ''}${kind}${extraTag}${!isVirt && a.starred ? `<span class="star">${ic('star', 'fill')}</span>` : ''}<time datetime="${isoDate(a.date)}">${ago(a.date)}</time></div>`;
  const title = `<h3>${esc(a.title)}</h3>`;
  const snip = !isVirt && a.text ? `<p>${esc(a.text.slice(0, 260))}</p>` : '';
  const img = c => a.image ? `<img class="${c}" src="${esc(a.image)}" alt="" loading="lazy" decoding="async" referrerpolicy="no-referrer">` : '';
  // VoiceOver: each article is one button whose name leads with its title (swipe actions have buttons in the reader)
  const spokenKind = paired
    ? ['Video and podcast episode', left.replace(/(\d+)h/, '$1 hours').replace(/(\d+)m\b/, '$1 minutes')].filter(Boolean).join(', ')
    : a.video ? (isVirt ? 'Video from article' : 'Video') : a.audio ? ['Podcast episode', left.replace(/(\d+)h/, '$1 hours').replace(/(\d+)m\b/, '$1 minutes')].filter(Boolean).join(', ') : '';
  const said = [a.title, srcLabel, spokenKind, cadTag, agoSpoken(a.date), a.read ? '' : 'Unread', pinned ? 'Prioritized' : '', !isVirt && a.starred ? 'Starred' : ''].filter(Boolean).join(', ');
  const inner = `<div class="inner" role="button" tabindex="0" aria-label="${esc(said)}">`;
  let acts = '';
  if (audHub) {
    const qd = HUBS.isQueued(a.id);
    acts = `<div class="item-acts"><button type="button" class="iact" data-act="playrow" data-aid="${esc(a.id)}" aria-label="${esc('Play now: ' + a.title)}">${ic('play', 'fill')}</button><button type="button" class="iact${qd ? ' on' : ''}" data-act="qnext" data-aid="${esc(a.id)}" data-kind="audio" aria-pressed="${qd}" aria-label="${esc((qd ? 'In Up Next: ' : 'Play next: ') + a.title)}">${ic(qd ? 'check' : 'plus')}</button></div>`;
  } else if (vidHub) {
    const qd = HUBS.isQueued(a.id);
    acts = `<div class="item-acts"><button type="button" class="iact${qd ? ' on' : ''}" data-act="qnext" data-aid="${esc(a.id)}" data-kind="video" aria-pressed="${qd}" aria-label="${esc((qd ? 'In Up Next: ' : 'Play next: ') + a.title)}">${ic(qd ? 'check' : 'plus')}</button></div>`;
  }
  if (v === 'row') return `<li class="${cls}" data-id="${esc(a.id)}" data-v="row">${inner}<div class="row"><div class="txt">${meta}${title}</div>${img('thumb')}</div></div>${acts}</li>`;
  const badge = paired ? `<span class="badge">${ic('play', 'fill')}${ic('headphones')}${left || 'Paired'}</span>`
    : a.video ? `<span class="badge">${ic('play', 'fill')}${isVirt ? (left || 'From article') : (left || 'Video')}</span>`
    : a.audio ? `<span class="badge">${ic('headphones')}${left || 'Episode'}</span>` : '';
  return `<li class="${cls}" data-id="${esc(a.id)}" data-v="${v}">${inner}${a.image ? `<div class="media">${img('cimg')}${badge}</div>` : ''}<div class="body">${meta}${title}${snip}</div></div>${acts}</li>`;
}

function groupHead(g, collapsed) {
  const unread = g.items.reduce((n, a) => n + !a.read, 0);
  let icon = '', label, big = g.type !== 'day' && g.type !== 'priority', open = '';
  if (g.type === 'priority') { icon = ic('pin', 'fill'); label = 'Priority'; }
  else if (g.type === 'feed') { const f = S.feedMap.get(g.id); icon = favicon(f); label = f?.title || 'Feed'; open = `<button class="iconbtn gopen" data-act="gopen" title="Open ${esc(label)}" aria-label="Open ${esc(label)}">${ic('chev')}</button>`; }
  else if (g.type === 'folder') { icon = ic('folder'); label = g.name || 'Other feeds'; if (g.name) open = `<button class="iconbtn gopen" data-act="gopen" title="Open ${esc(label)}" aria-label="Open ${esc(label)}">${ic('chev')}</button>`; }
  else label = g.label;
  return `<li class="ghead${big ? ' big' : ''}${g.type === 'priority' ? ' prio' : ''}${collapsed ? ' collapsed' : ''}" data-g="${esc(g.key)}">
    <h2 class="gh"><button class="gtoggle" data-act="gtoggle" aria-expanded="${!collapsed}"><span class="chev">${ic('chev')}</span>${icon}<span class="gname">${esc(label)}</span>${unread ? `<span class="gn" title="${unread} unread">${unread}${srText(' unread')}</span>` : ''}</button></h2>
    ${unread ? `<button class="gread" data-act="gread" title="Mark these ${unread} as read" aria-label="Mark ${unread} in ${esc(label)} as read">${ic('check')}Mark read</button>` : ''}${open}</li>`;
}

// bg: a background refresh — new articles above you are announced, never scrolled into your way.
// top: a fresh list (new view or search) that starts at the top.
function renderList({ bg = false, top = false } = {}) {
  const ul = $('#list');
  const isShows = S.view.type === 'shows';
  if (isShows) { buildList(); if (top) ul.scrollTop = 0; showNewPill(0); return; }
  const anchors = top || ul.scrollTop <= 0 && !bg ? [] : listAnchors();
  const before = new Set(S.list);
  buildList();
  if (top) { ul.scrollTop = 0; showNewPill(0); return; }
  const kept = restoreAnchor(anchors);
  if (bg && kept && before.size) {
    const i = S.list.indexOf(kept);
    let n = 0; for (let j = 0; j < i; j++) if (!before.has(S.list[j])) n++;
    if (n) showNewPill(newAbove + n);
  }
}
function buildShows() {
  const ul = $('#list');
  S.list = []; S.groups = new Map();
  showNewPill(0);
  $$('#shows-bar [data-sk]').forEach(b => {
    const on = b.dataset.sk === S.showKind;
    b.classList.toggle('on', on); b.setAttribute('aria-pressed', on);
  });
  const shows = showList(counts().byFeed, { kind: S.showKind });
  if (!shows.length) {
    const what = S.showKind === 'podcast' ? 'podcasts' : S.showKind === 'video' ? 'video channels' : 'shows';
    const act = S.showKind !== 'all' ? `<button class="btn" data-act="showallkinds">Show all</button>` : `<button class="btn primary" data-act="add">${ic('plus')} Add a feed</button>`;
    patchHTML(ul, `<li class="list-empty"><div class="big" aria-hidden="true">${S.showKind === 'video' ? '📺' : '🎧'}</div><b>No ${what} here</b><p>${S.showKind === 'all' ? 'Subscribe to a podcast or YouTube channel to see it here.' : 'Try switching the filter above.'}</p>${act}</li>`);
    return;
  }
  const h = shows.map(s => {
    const letter = esc((s.title || '?').trim()[0] || '?');
    const art = s.art
      ? `<img class="show-img" src="${esc(s.art)}" data-l="${letter}" data-k="${s.kind}" alt="" loading="lazy" decoding="async" referrerpolicy="no-referrer">`
      : `<span class="show-art-l${s.kind === 'video' ? ' yt' : ''}" aria-hidden="true">${letter}</span>`;
    const badge = s.unread > 999 ? '999+' : s.unread;
    const said = [s.title, s.kind, `${s.unread} unread`, s.priority ? 'prioritized' : ''].filter(Boolean).join(', ');
    return `<li class="show-li"><button type="button" class="show-tile${s.unread ? '' : ' zero'}${s.priority ? ' prio' : ''}" data-feed="${esc(s.id)}" aria-label="${esc(said)}"><span class="show-art"><span class="show-pic">${art}</span>${s.unread ? `<span class="show-badge" aria-hidden="true">${badge}</span>` : ''}${s.priority ? `<span class="show-prio" aria-hidden="true">${ic('pin', 'fill')}</span>` : ''}<span class="show-kind" aria-hidden="true">${ic(s.kind === 'video' ? 'play' : 'headphones', s.kind === 'video' ? 'fill' : '')}</span></span><span class="show-title">${esc(s.title)}</span></button></li>`;
  }).join('');
  patchHTML(ul, h);
}
function buildList() {
  const ul = $('#list'), isShows = S.view.type === 'shows';
  document.body.classList.toggle('shows-view', isShows);
  $('#listpane').classList.toggle('shows', isShows);
  ul.classList.toggle('shows-grid', isShows);
  $('#shows-bar').hidden = !isShows;
  if (isShows) return buildShows();
  const audHub = audioHubActive(), vidHub = videoHubActive();
  const arr = visibleArticles();
  const lay = vidHub ? 'cards' : layoutMode();
  $('#listpane').classList.toggle('cards', lay === 'cards');
  $('#listpane').classList.toggle('audio-hub', audHub);
  $('#listpane').classList.toggle('video-hub', vidHub);
  const lb = $('#btn-layout');
  if (lb.dataset.l !== lay) {
    lb.dataset.l = lay; lb.innerHTML = ic(lay === 'cards' ? 'list' : 'grid');
    lb.title = lay === 'cards' ? 'Show as list' : 'Show as cards'; lb.setAttribute('aria-label', lb.title);
  }
  const hubPrefix = audHub ? audioHubHtml(hubAudioScopeItems(S.view), arr)
    : vidHub ? videoHubHtml(hubVideoCandidates(S.view))
    : '';
  if (!arr.length) {
    S.list = []; S.groups = new Map();
    const q = S.query.trim();
    let msg;
    const vf = S.view.type === 'feed' && S.feedMap.get(S.view.id);
    if (vf && vf.error) msg = `<div class="big">⚠️</div><b>Couldn't load this feed</b><p>${esc(vf.error)}</p><p class="hint" style="word-break:break-all">${esc(vf.url)}</p><button class="btn primary" data-act="retry">${ic('refresh')} Try again</button>`;
    else if (!S.feeds.length && AC.welcome) msg = `<div class="big">🍽️</div><b>Pick your feeds</b><p>${AC.welcome.topics ? 'Choose a few topics to start with, or add your own.' : "Start from a ready-made list and untick what you don't want."}</p><button class="btn primary" data-act="welcome">${ic('check')} Pick feeds</button>${AC.welcome.topics ? `<p><button class="btn" data-act="add">${ic('plus')} Add a feed</button></p>` : ''}`;
    else if (!S.feeds.length && haHosted() && !AC.auth && !localStorage.getItem('feedme.local')) msg = `<div class="big">🍽️</div><b>Sign in to get your feeds</b><p>Your subscriptions and starred articles live in your Home Assistant account, on every device.</p><button class="btn primary" data-act="signin">Sign in</button><p><button class="btn" data-act="local">Use on this device only</button></p>`;
    else if (!S.feeds.length && AC.busy) msg = `<div class="big">⏳</div><b>Getting your feeds…</b>`;
    else if (!S.feeds.length) msg = `<div class="big">🍽️</div><b>Nothing on the menu yet</b><p>Add a feed to get started.</p><button class="btn primary" data-act="add">${ic('plus')} Add a feed</button>`;
    else if (q) msg = `<div class="big">🔎</div><b>No matches for “${esc(q)}”</b>`;
    else if (S.view.type === 'starred') msg = `<div class="big">⭐</div><b>No starred articles</b><p>Swipe an article left, or tap the star, to keep it here.</p>`;
    else if (S.refreshing) msg = `<div class="big">⏳</div><b>Fetching your feeds…</b>`;
    // nothing to show yet because nothing could be fetched: say why, and that it comes back by itself
    else if (!S.query && !S.feeds.some(f => f.lastFetched) && navigator.onLine === false) msg = `<div class="big">📡</div><b>You're offline</b><p>Your feeds will load as soon as you're back online.</p><button class="btn" data-act="refreshall">${ic('refresh')} Try again</button>`;
    else if (!S.query && S.feeds.length && S.feeds.every(f => f.error)) msg = `<div class="big">⚠️</div><b>Couldn't load your feeds</b><p>${esc(S.feeds[0].error)}</p><button class="btn primary" data-act="refreshall">${ic('refresh')} Try again</button>`;
    else if (S.settings.filter === 'unread') msg = `<div class="empty-ic" aria-hidden="true">${ic('checks')}</div><b>You're all caught up</b><p>Nothing unread here.</p><div class="empty-acts"><button class="btn" data-act="showall">Show read articles</button><button class="btn" data-act="refreshall">${ic('refresh')}Refresh</button></div>`;
    else msg = `<div class="big">📭</div><b>No articles</b><p>Try refreshing.</p>`;
    const pop = caughtIn; caughtIn = false;
    patchHTML(ul, `${hubPrefix}<li class="list-empty${pop ? ' caught-in' : ''}">${msg.replace('<div class="big">', '<div class="big" aria-hidden="true">')}</li>`);
    return;
  }
  const g = groupMode(), groups = groupArticles(arr, g);
  S.groups = new Map(groups.map(x => [x.key, x]));
  const ids = []; let h = hubPrefix, shown = 0, total = 0;
  for (const grp of groups) {
    const collapsed = S.collapsedGroups.has(grp.key);
    if (shown >= S.listLimit) { if (!collapsed) total += grp.items.length; continue; }
    if (g !== 'none') h += groupHead(grp, collapsed);
    if (collapsed) continue;
    total += grp.items.length;
    const items = grp.items.slice(0, S.listLimit - shown);
    // at large text sizes no headline over a picture: the text would cover it (Dynamic Type)
    items.forEach((a, i) => { h += itemHtml(a, lay === 'compact' ? 'row' : !vidHub && i === 0 && a.image && !document.documentElement.classList.contains('dt-xl') ? 'hero' : 'card'); ids.push(a.id); });
    shown += items.length;
  }
  S.list = ids;
  if (total > shown) h += `<li><button class="more" data-act="more">Show ${Math.min(200, total - shown)} more of ${total - shown}</button></li>`;
  if (arr.some(a => !a.read)) h += `<li class="endall"><button class="endread" data-act="endread">${ic('checks')}<span>Mark all as read</span></button></li>`;
  patchHTML(ul, h);
  seenWatch(arr);
}

function updateItem(a) {
  const el = $(`#list .item[data-id="${CSS.escape(a.id)}"]`);
  if (!el) return;
  tplEl.innerHTML = itemHtml(a, el.dataset.v);
  const n = tplEl.content.firstElementChild; n._h = n.outerHTML;
  const had = el.contains(document.activeElement);
  el.replaceWith(n); tplEl.innerHTML = '';
  if (had) $(':scope > .inner', n)?.focus({ preventScroll: true });
}

function nextIn(dir = 1, fromId = S.selectedId, unreadOnly = false) {
  const i = S.list.indexOf(fromId);
  for (let j = i + dir; j >= 0 && j < S.list.length; j += dir) {
    const a = getItem(S.list[j]);
    if (!unreadOnly || (a && !a.read)) return a;
  }
  return null;
}

function renderReader() {
  const a = getItem(S.selectedId);
  const reader = $('#reader'), body = $('#rbody');
  reader.classList.toggle('empty', !a);
  $('#rprog').style.width = 0;
  if (!a) {
    const c = counts();
    body.innerHTML = `<div class="welcome"><img src="icon.svg" alt="">
      <h2>${S.feeds.length ? (c.total ? `${c.total} unread article${c.total === 1 ? '' : 's'}` : "You're all caught up") : 'Welcome to Feed Me'}</h2>
      <p>${S.feeds.length ? `from ${S.feeds.length} feed${S.feeds.length === 1 ? '' : 's'}. Pick something to read.` : 'Add a website or import an OPML file to begin.'}</p></div>`;
    doctorSync(true);
    return;
  }
  const r = readerHtml(a);
  if (r.vidArt && YTW.autoplayNext === r.vidArt.id) YTW.autoplayNext = ''; // asked to start playing: this is it
  const rf = YTW.reuseFrame && r.vid && YTW.reuseFrame.targetVid === r.vid ? YTW.reuseFrame : null;
  if (rf) YTW.reuseFrame = null;
  else if (YTW.reuseFrame) ytClearReuse();
  let reused = false;
  if (rf) {
    const curPost = $(':scope > .post', body);
    const curPlayer = curPost && $(':scope > .player', curPost);
    if (curPlayer && curPlayer.contains(rf.el)) {
      const tpl = document.createElement('template');
      tpl.innerHTML = r.html;
      const newPost = tpl.content.firstElementChild;
      const newPlayer = newPost && $(':scope > .player', newPost);
      if (newPlayer) {
        const before = [], after = [];
        let seen = false;
        for (const n of [...newPost.childNodes]) {
          if (n === newPlayer) { seen = true; continue; }
          if (seen) after.push(n); else before.push(n);
        }
        while (curPlayer.previousSibling) curPlayer.previousSibling.remove();
        while (curPlayer.nextSibling) curPlayer.nextSibling.remove();
        if (before.length) curPlayer.before(...before);
        if (after.length) curPlayer.after(...after);
        reused = true;
      }
    }
  }
  if (!reused) {
    // the pager already built this page in a neighbor pane (pictures decoded): move it in rather than build it again,
    // then put the real player back where its still picture is
    const pre = pgTake(a.id, r.still);
    if (pre) {
      body.replaceChildren(pre);
      if (rf) {
        const st = $(':scope > .player.still', pre);
        const wrap = document.createElement('div'); wrap.className = 'player'; wrap.append(rf.el);
        if (st) st.replaceWith(wrap);
        else $(':scope > .player', pre)?.replaceWith(wrap);
        reused = true;
      } else {
        const st = r.player !== r.stillPlayer && $(':scope > .player.still', pre);
        if (st) { st.insertAdjacentHTML('beforebegin', r.player); st.remove(); }
      }
    } else {
      body.innerHTML = r.html;
      if (rf) {
        const slot = $(':scope .post > .player iframe[data-ytw]', body);
        if (slot) slot.replaceWith(rf.el);
        else $(':scope .post > .player', body)?.replaceChildren(rf.el);
        reused = true;
      }
    }
  }
  if (reused && rf) {
    const el = rf.el, targetVid = r.vid, start = rf.start;
    el.title = a.title || '';
    el.dataset.ytw = targetVid;
    el.dataset.ready = '';
    const curFrame = [...YTW.frames.values()].find(x => x.el === el);
    if (curFrame) { curFrame.state = -1; curFrame.t = start; curFrame.d = 0; curFrame.endedNotified = false; curFrame.lastSave = 0; }
    ytPost(el, 'load', { v: targetVid, t: start });
    if (YTW.reuseTimer) clearTimeout(YTW.reuseTimer);
    YTW.reuseTarget = targetVid;
    YTW.reuseTimer = setTimeout(() => {
      YTW.reuseTimer = 0;
      if (el.isConnected && el.dataset.ytw === targetVid && el.dataset.ready !== '1') {
        el.src = ytWrapUrl(targetVid, start, true);
      }
    }, 1500);
  }
  const { aud, vid, directVid, durVal } = r;
  if (aud || vid || directVid) linkTimestamps($('.content', body), durVal);
  if (aud) updateEpisodeUI();
  if (directVid && !NATIVE) {
    const vel = $('.player video', body);
    if (vel) {
      vel.addEventListener('play', () => { ytCancelCountdown(); HUBS.onPlayStart(a.id); });
      vel.addEventListener('ended', () => {
        a.done = true; a.pos = 0;
        if (!a.read) { a.read = true; scheduleNavOnly(); }
        markDirty(a); syncPairedState(a, { done: true, read: true }); flush();
        HUBS.onPlayFinish(a.id); updateItem(a);
        if (NP.sleepMins === 'end') {
          NP.sleepMins = 0; NP.sleepAt = 0; clearInterval(NP.sleepTimer); NP.sleepTimer = 0;
          npSync(); syncNativeAudioQueue();
          toast('Sleep timer: stopped at end of video');
        } else if (S.settings.autoplayNext !== false) {
          const nx = ytNextItem(a.id);
          if (nx) ytStartCountdown(nx, a.id);
        } else {
          const nx = ytNextItem(a.id);
          if (nx) toast('Video finished', 'Play next', () => ytAdvance(true, nx));
        }
      });
    }
  }
  if (vid) { ytWatch(body); updateVideoUI(); wireToolbar($('.vctl', body)); }
  ytRenderCountdown();
  doctorSync(true);
  updateReaderBar();
}

// An article's page as HTML, with no side effects. html is the reader's; still is the same page with a picture where
// the player goes, for the pager's neighbor panes (nothing loads or plays there until the page becomes current)
function readerHtml(a) {
  const isVirt = !!a.virtVideo;
  const f = S.feedMap.get(isVirt ? a.viaFeedId : a.feedId);
  const { vid: pVid, pod: pPod } = pairRole(a);
  const paired = !isVirt && !!(pVid && pPod);
  const offlinePaired = paired && navigator.onLine === false;
  const showFull = !isVirt && fullShown(a);
  // For paired episodes, prefer whichever side carries richer show notes (often the podcast RSS has chapters & links).
  const notesArt = paired && ((pPod.words || 0) > (pVid.words || 0) * 1.15 || (/\d:\d\d/.test(pPod.text || '') && !/\d:\d\d/.test(pVid.text || ''))) ? pPod : a;
  // stored by an older sanitize() and not yet cleaned again (SANITIZE_V): cleaned before it's shown
  if (!isVirt && RESAN.todo) for (const x of new Set([a, notesArt])) if (RESAN.todo.has(x.id)) resanitize(x);
  const content = isVirt ? '' : ytWrapHtml(httpsHtml(showFull ? a.full : notesArt.html));
  const words = isVirt ? 0 : (showFull ? a.fullWords : notesArt.words);
  const mins = Math.max(1, Math.round((words || 0) / 230));
  const vidArt = offlinePaired ? null : pVid;
  const vid = vidArt?.video || '';
  const directVid = !vid && !!a.mediaVideo && !!a.audio;
  const heroNeeded = !isVirt && !vid && !a.audio && !pPod && a.image && !content.includes(a.image.split('?')[0].split('/').pop());
  const isNarr = !isVirt && isNarratedArticle(a);
  const audArt = offlinePaired ? pPod : (!vid && a.audio && (!directVid || !!NATIVE) ? a : null);
  const aud = !!audArt;
  // Home: an app's event has its own buttons and no page to read; an article someone sent reads like any other
  const hm = a.home, hmApp = !!hm && !hm.share;
  const thin = !isVirt && !hmApp && !vid && !aud && !showFull && a.link && (hm ? hm.cut : (a.words || 0) < 150);
  // YouTube refuses to embed in a page with no web address (the app's bundled page: error 153): there it plays in our
  // player page (YT_WRAP), or else the picture opens the video in a browser sheet
  const ytStart = vidArt && !vidArt.done && (vidArt.pos || 0) >= 5 ? Math.floor(vidArt.pos) : 0;
  const ytAuto = !!(vidArt && YTW.autoplayNext === vidArt.id);
  const player = directVid && !NATIVE
    ? `<div class="player"><video src="${esc(a.audio)}" controls playsinline preload="metadata"${a.image ? ` poster="${esc(a.image)}"` : ''}></video></div>`
    : !vid ? ''
    : YT_WRAP ? `<div class="player"><iframe src="${esc(ytWrapUrl(vid, ytStart, ytAuto))}" data-ytw="${esc(vid)}" title="${esc(a.title)}" allow="${YT_ALLOW}" allowfullscreen></iframe></div>`
    : ytLink(vid);
  const nx = nextIn(1, a.id, true) || nextIn(1, a.id);
  const podPairAction = audArt && !offlinePaired && !paired && !directVid && !isNarr && !S.feedMap.get(audArt.feedId)?.home // (Home has no show to pair)
    ? (pairedFeed(S.feedMap.get(audArt.feedId))
      ? `<button class="btn" data-act="linkep" data-aid="${esc(audArt.id)}">${ic('link')}Link video…</button>`
      : `<button class="btn" data-act="pairfeed" data-fid="${esc(audArt.feedId)}">${ic('link')}Pair YouTube…</button>`)
    : '';
  const epBtns = aud && !isNarr ? (directVid && nativeHas('video')
    ? `<div class="ep-btns"><button class="btn primary" data-act="play" data-aid="${esc(audArt.id)}"></button><button class="btn" data-act="watch">${ic('tv')}Watch</button>${APP_DL ? `<button class="btn" data-act="dl" data-aid="${esc(audArt.id)}"></button>` : ''}</div>`
    : `<div class="ep-btns"><button class="btn primary" data-act="play" data-aid="${esc(audArt.id)}"></button>${APP_DL ? `<button class="btn" data-act="dl" data-aid="${esc(audArt.id)}"></button>` : ''}${podPairAction}</div>`) : '';
  const artLink = safeUrl(a.link), kickerLink = !isVirt && (safeUrl(f?.siteUrl) || artLink), follow = !isVirt && homeFollowable(a);
  const durVal = (audArt?.dur || pPod?.dur || vidArt?.dur || 0);
  const pic = a.image || vidArt?.image || (vid ? `https://i.ytimg.com/vi/${encodeURIComponent(vid)}/hqdefault.jpg` : '');
  const stillPlayer = /<(iframe|video)\b/.test(player) ? `<div class="player still">${pic ? `<img src="${esc(pic)}" alt="" referrerpolicy="no-referrer">` : ''}</div>` : player;
  const equivBar = hubEquivBarHtml(a);
  const refsArt = hubRefsArtHtml(a);
  const refsTop = hubRefsTopHtml(a);
  const virtBanner = hubVirtBannerHtml(a);
  const narrBar = isNarr ? hubNarratedBarHtml(a) : '';
  const page = player => `<article class="post">
    ${isVirt ? `<span class="kicker">${favicon(f)} Via ${esc(f?.title || 'article')}</span>`
      : hm || !kickerLink ? `<span class="kicker">${favicon(f)} ${esc(f?.title || '')}</span>`
      : `<a class="kicker" href="${esc(kickerLink)}" target="_blank" rel="noopener noreferrer">${favicon(f)} ${esc(f?.title || '')}</a>`}
    <h1 tabindex="-1">${hmApp || !artLink ? esc(a.title) : `<a href="${esc(artLink)}" target="_blank" rel="noopener noreferrer">${esc(a.title)}</a>`}</h1>
    <div class="byline">${a.author ? `<span>${esc(a.author)}</span>` : ''}<span title="${esc(fullDate(a.date))}">${esc(shortDate(a.date))}</span>${durVal ? `<span>${fmtDur(durVal)}</span>` : words && !vid ? `<span>${mins} min read</span>` : ''}</div>
    ${equivBar}${refsArt}
    ${offlinePaired ? `<div class="notice">${ic('headphones')}<span>Offline — playing the paired podcast audio.</span></div>` : ''}
    ${player}${vid ? videoBar(vidArt, pPod, a.id) : ''}${virtBanner}${narrBar}${aud && !isNarr ? `<div class="episode" data-aid="${esc(audArt.id)}">${audArt.image ? `<img class="ep-art" src="${esc(audArt.image)}" alt="" referrerpolicy="no-referrer">` : ''}<div class="ep-ctl">${epBtns}<span class="ep-time"></span><div class="ep-bar"><i></i></div></div></div>` : ''}${heroNeeded ? `<figure class="hero"><img src="${esc(a.image)}" alt="" referrerpolicy="no-referrer"></figure>` : ''}
    ${thin ? `<div class="notice">${ic('doc')}<span>${hm?.share ? 'Sent as a preview.' : 'This feed only includes a preview.'}</span><button class="btn" data-act="full">Load full article</button></div>` : ''}
    ${showFull ? `<div class="notice">${ic('doc')}<span>Showing text extracted from the original page.</span><button class="btn" data-act="full">Show feed version</button></div>` : ''}
    ${refsTop}
    ${isVirt ? '' : `<div class="content">${content || `<p>${esc(notesArt.text || a.text)}</p>`}</div>`}
    <div class="post-foot">
      ${hmApp ? `<div class="homeacts">${(hm.actions || []).map((x, i) => `<button class="btn${i ? '' : ' primary'}" data-act="haction" data-i="${i}">${esc(x.label)}</button>`).join('')}${artLink ? `<button class="btn" data-act="hopen">${ic('external')} Open ${esc(hm.srcName || 'app')}</button>` : ''}</div>`
        : `<div class="row2">${vid ? '' /* the video bar has the YouTube link */ : artLink ? `<a class="btn" href="${esc(artLink)}" target="_blank" rel="noopener noreferrer">${ic('external')} ${a.audio ? 'Episode page on' : 'Read on'} ${esc(host(artLink) || 'site')}</a>` : ''}${follow ? `<button type="button" class="btn" data-act="hfollow">${ic('plus')} Follow ${esc(follow.title || host(follow.url) || 'this feed')}</button>` : ''}${!isVirt && homeOn() ? `<button type="button" class="btn" data-act="send">${ic('share')} Send to…</button>` : ''}</div>`}
      ${nx ? `<button class="next" data-act="next" data-id="${esc(nx.id)}"><small>Up next</small><b>${esc(nx.title)}</b><span>${esc(S.feedMap.get(nx.virtVideo ? nx.viaFeedId : nx.feedId)?.title || '')} · ${ago(nx.date)}</span></button>` : `<p class="hint">That's the end of this list. ✨</p>`}
    </div>
  </article>`;
  return { html: page(player), still: page(stillPlayer), player, stillPlayer, vidArt, aud: aud && !isNarr, vid, directVid, durVal };
}

function wireToolbar(bar) {
  if (!bar || 'focusGroup' in HTMLElement.prototype) return;
  const visible = () => [...bar.querySelectorAll('button')].filter(b => !b.hidden);
  visible().forEach((b, i) => (b.tabIndex = i ? -1 : 0));
  bar.addEventListener('focusin', ({ target }) => {
    const items = visible();
    if (items.includes(target)) items.forEach(b => (b.tabIndex = b === target ? 0 : -1));
  });
  bar.addEventListener('keydown', e => {
    const items = visible(), i = items.indexOf(document.activeElement);
    if (i < 0) return;
    const rtl = getComputedStyle(bar).direction === 'rtl';
    let next = -1;
    if (e.key === 'ArrowRight') next = (i + (rtl ? -1 : 1) + items.length) % items.length;
    else if (e.key === 'ArrowLeft') next = (i + (rtl ? 1 : -1) + items.length) % items.length;
    else if (e.key === 'Home') next = 0;
    else if (e.key === 'End') next = items.length - 1;
    if (next < 0) return;
    e.preventDefault(); e.stopPropagation();
    items[next].focus();
  });
}

function videoBar(a, pod = null, id = S.selectedId) {
  const nx = ytNextItem(id);
  const qn = tvQueueFrom(id).length;
  const hasApp = nativeHas('openApp');
  const t = a.pos || 0, d = a.dur || pod?.dur || 0, cont = t >= 5 && !a.done;
  const f = S.feedMap.get(a.feedId), pf = pairedFeed(f);
  const hoOn = handoffEnabledFor(a);
  const art = pod ? (pod.image || S.feedMap.get(pod.feedId)?.image || '') : '';
  // the paired podcast is one card: what it is, its state, one way to listen, and one setting; tuning hides behind quiet links
  const pairCard = pod ? `
    <div class="vpod" role="group" aria-label="Podcast version">
      <div class="vpod-h">
        ${art ? `<img class="vpod-art" src="${esc(art)}" alt="" referrerpolicy="no-referrer">` : `<span class="vpod-art">${ic('headphones')}</span>`}
        <span class="vpod-t"><b>Podcast version</b><small>${esc(S.feedMap.get(pod.feedId)?.title || '')}</small></span>
        <button type="button" class="btn" data-act="pairlisten" data-aid="${esc(pod.id)}" title="Play the paired podcast audio now">${ic('headphones')}Listen</button>
      </div>
      <label class="vpod-row"><span>Keep playing as audio when locked</span><input type="checkbox" class="sw" role="switch" data-act="ythandoff"${hoOn ? ' checked' : ''}></label>
      <div class="vpod-acts">
        ${APP_DL ? `<button type="button" class="vlink" data-act="pairdl" data-aid="${esc(pod.id)}"></button>` : ''}
        <button type="button" class="vlink" data-act="ytsync" title="Adjust audio offset for podcast ads/intros"></button>
        <button type="button" class="vlink" data-act="linkep" data-aid="${esc(a.id)}">Change episode</button>
      </div>
      <div class="vsync" hidden>
        <span>Audio vs video</span>
        <button type="button" class="btn" data-act="ytsyncadj" data-dt="-30">−30s</button>
        <button type="button" class="btn" data-act="ytsyncadj" data-dt="-15">−15s</button>
        <b></b>
        <button type="button" class="btn" data-act="ytsyncadj" data-dt="15">+15s</button>
        <button type="button" class="btn" data-act="ytsyncadj" data-dt="30">+30s</button>
        <button type="button" class="btn" data-act="ytsyncreset">Reset</button>
      </div>
    </div>`
    : pf ? `<div class="vplat"><button type="button" class="vlink" data-act="linkep" data-aid="${esc(a.id)}">${ic('link')}Link podcast episode…</button></div>`
    : '';
  const html = `<div class="vbar">
    <div class="vctl" role="toolbar" aria-label="Video controls">
      <button type="button" class="btn primary vplay" data-act="ytplay"></button>
      <button type="button" class="iconbtn vbtn" data-act="ytback" title="Back 15 seconds" aria-label="Back 15 seconds in video">${ic('rew')}</button>
      <button type="button" class="btn vad" data-act="ytad" title="Skip ahead 1 minute"></button>
      <button type="button" class="btn vundo" data-act="ytundo" title="Go back to where you started skipping" aria-label="Undo skipping" hidden>Undo</button>
      ${nx ? `<button type="button" class="iconbtn vbtn" data-act="ytnext" title="Next: ${esc(nx.title)}" aria-label="Next video: ${esc(nx.title)}">${ic('next')}</button>` : ''}
      <button type="button" class="iconbtn vbtn" data-act="vqueue" title="Up Next queue" aria-label="Up Next queue">${ic('list')}</button>
    </div>
    ${pairCard}
    <div class="vplat">
      <button type="button" class="vlink" data-act="ytopen"></button>
      <button type="button" class="vlink" data-act="vsleep" title="Sleep timer" aria-label="Sleep timer, off">${ic('moon')}Sleep</button>
      ${hasApp && qn > 1 ? `<button type="button" class="vlink" data-act="ytqueue" aria-label="Queue ${qn} unread videos in YouTube">${ic('list')}Queue ${qn} in YouTube</button>` : ''}
      ${!a.virtVideo && !pf && !f?.home ? `<button type="button" class="vlink" data-act="pairfeed" data-fid="${esc(a.feedId)}">${ic('link')}Pair podcast…</button>` : ''}
    </div>
  </div>`;
  // labels come from one place (vbarLabels), so the first paint and every update agree
  const tpl = document.createElement('template'); tpl.innerHTML = html;
  vbarLabels(tpl.content.firstElementChild, { a, pod, t, d, on: false, f: null });
  return tpl.innerHTML;
}
function vbarLabels(bar, { a, pod, t, d, on, f }) {
  const pb = $('[data-act=ytplay]', bar);
  if (pb) {
    const label = on ? 'Pause' : a.done || f?.state === 0 ? 'Play again' : t >= 5 ? 'Resume' : 'Play';
    pb.innerHTML = ic(on ? 'pause' : 'play', 'fill') + label + (label === 'Resume' || on ? `<small>${fmtTime(t)}</small>` : '') // the total is in the byline;
    pb.setAttribute('aria-label', label === 'Resume' ? `Resume video at ${fmtTime(t)}` : label === 'Play again' ? 'Play video again' : `${label} video`);
  }
  const ad = $('[data-act=ytad]', bar), un = $('[data-act=ytundo]', bar);
  const run = YTW.run && YTW.run.aid === a.id ? YTW.run : null;
  if (ad) {
    ad.innerHTML = ic('skipad') + (run ? fmtTime(run.n) + ' skipped' : 'Skip ad');
    ad.setAttribute('aria-label', 'Skip ad, ahead 1 minute' + (run ? `, ${fmtTime(run.n)} skipped so far` : ''));
  }
  if (un) un.hidden = !run;
  const ho = $('[data-act=ythandoff]', bar);
  if (ho && pod) ho.checked = handoffEnabledFor(a);
  const pdl = $('[data-act=pairdl]', bar);
  if (pdl && pod) {
    const x = DL.get(pod.id), waiting = x?.state === 'progress' && !x.p && S.settings.dlWifi && NET.unmetered === false;
    pdl.innerHTML = !x ? ic('download') + 'Download audio' : x.state === 'done' ? ic('check') + 'Audio saved' : ic('download') + (waiting ? 'Waiting for Wi-Fi' : Math.round((x.p || 0) * 100) + '%');
    pdl.title = !x ? 'Download paired podcast audio for offline & instant pocket handoff' : x.state === 'done' ? 'Remove downloaded audio' : 'Cancel download';
  }
  const off = epOffset(a.id, a.feedId), offTxt = off === 0 ? '0s' : `${off > 0 ? '+' : '−'}${Math.abs(off)}s`;
  const sb = $('[data-act=ytsync]', bar);
  if (sb && pod) {
    sb.classList.toggle('on', YTW.showSyncBar || off !== 0);
    sb.setAttribute('aria-expanded', String(!!YTW.showSyncBar));
    sb.innerHTML = ic('sliders') + (off ? `Aligned ${offTxt}` : 'Align audio');
  }
  const syncRow = $('.vsync', bar);
  if (syncRow && pod) { syncRow.hidden = !YTW.showSyncBar; const val = $('b', syncRow); if (val) val.textContent = offTxt; }
  const op = $('[data-act=ytopen]', bar);
  if (op) {
    const cont = t >= 5 && !a.done;
    op.innerHTML = ic('external') + (cont ? `Continue in YouTube at ${fmtTime(t)}` : 'Open in YouTube');
    op.setAttribute('aria-label', cont ? `Continue in YouTube at ${fmtTime(t)}` : 'Open in YouTube');
  }
  const vs = $('[data-act=vsleep]', bar);
  if (vs) {
    const endSleep = NP.sleepMins === 'end';
    const left = !endSleep && NP.sleepAt ? Math.max(1, Math.ceil((NP.sleepAt - Date.now()) / 60e3)) : 0;
    vs.innerHTML = ic('moon') + (endSleep ? 'End of show' : left ? `${left}m left` : 'Sleep');
    vs.classList.toggle('on', endSleep || !!left);
    vs.setAttribute('aria-label', endSleep ? 'Sleep timer, end of current show' : left ? `Sleep timer, ${left} minute${left === 1 ? '' : 's'} left` : 'Sleep timer, off');
  }
  ytRenderCountdown();
}
function updateReaderBar() {
  miniDup(); // another article: the mini player may be needed again
  const a = getItem(S.selectedId); if (!a) return;
  const rb = $('#btn-read'), sb = $('#btn-star'), fb = $('#btn-full');
  rb.innerHTML = ic('dot', a.read ? '' : 'fill'); rb.title = a.read ? 'Mark unread' : 'Mark read'; rb.classList.toggle('on', !a.read);
  rb.setAttribute('aria-label', a.read ? 'Mark as unread' : 'Mark as read');
  sb.innerHTML = ic('star', a.starred ? 'fill' : ''); sb.classList.toggle('on', !!a.starred); sb.title = a.starred ? 'Unstar' : 'Star';
  sb.disabled = !!a.virtVideo;
  sb.setAttribute('aria-pressed', !!a.starred);
  fb.classList.toggle('on', !a.virtVideo && fullShown(a)); fb.disabled = !!a.virtVideo || !a.link || !!(a.home && !a.home.share); fb.setAttribute('aria-pressed', !a.virtVideo && fullShown(a));
  $('#btn-prev').disabled = !nextIn(-1); $('#btn-next').disabled = !nextIn(1);
  pgSoon(); // whatever changed here may change the neighbors too
}

/* ---------- reader pager ----------
   On a phone, swipe sideways in the reader for the next / previous article in the list's order (nextIn, as j / k and
   Previous / Next). The neighbors wait in panes either side, already built with their first pictures decoded, so
   the page under the finger is the real one; when it lands, renderReader moves that DOM into #rbody rather than
   building it again (pgTake). The panes are still copies: no iframe or player exists in them (each waits, detached
   and inert, until its page is current), and building them marks nothing read and changes no state. */
const PG = { timer: 0, drag: null, busy: false, raf: 0, hint: null };
const calm = () => matchMedia('(prefers-reduced-motion: reduce)').matches;
const pgPanes = () => [$('#rp-prev'), $('#rp-next')];
function pgBuild(pane, a) {
  const body = pane.firstElementChild;
  if (!a) { if (pane._id) { body.replaceChildren(); pane._id = pane._h = ''; } return; }
  const { still } = readerHtml(a);
  if (pane._id === a.id && pane._h === still) return;
  tplEl.innerHTML = still; // a template's content is inert: nothing in it loads yet
  const art = tplEl.content.firstElementChild, stash = [];
  // embeds and media wait aside, never connected, behind a box of the size they'll take
  for (const el of art.querySelectorAll('iframe,video,audio,embed,object')) {
    const ph = document.createElement('div'), w = +el.getAttribute('width'), h = +el.getAttribute('height');
    ph.className = 'pg-embed';
    if (el.localName === 'audio') ph.style.cssText = 'width:300px;max-width:100%;height:54px;aspect-ratio:auto';
    else if (el.localName !== 'iframe') ph.style.cssText = `width:${w || 300}px;max-width:100%;aspect-ratio:${w && h ? `${w}/${h}` : '2/1'}`;
    el.replaceWith(ph); stash.push([ph, el]);
  }
  art._stash = stash;
  const imgs = [...art.querySelectorAll('img')].slice(0, 4);
  for (const i of imgs) i.loading = 'eager'; // the first screenful: fetched and decoded now, not as it slides in
  body.replaceChildren(art); tplEl.innerHTML = '';
  pane._id = a.id; pane._h = still;
  for (const i of imgs) i.decode?.().catch(() => {});
}
// the pane's page for this article, if it's built from exactly this HTML (else the reader builds it afresh)
function pgTake(id, still) {
  for (const pane of pgPanes()) {
    const art = pane.firstElementChild.firstElementChild;
    if (!art || pane._id !== id || pane._h !== still) continue;
    pane._id = pane._h = '';
    for (const [ph, el] of art._stash || []) ph.replaceWith(el);
    art._stash = null;
    return art;
  }
  return null;
}
function pgSoon() {
  clearTimeout(PG.timer);
  if (isPhone() && document.body.classList.contains('reading')) PG.timer = setTimeout(pgPrep, 120);
}
// next first (the way most people read), then previous in a task of its own, so neither makes a long frame
function pgPrep() {
  if (PG.drag?.on || PG.busy) return pgSoon();
  if (!S.selectedId || !document.body.classList.contains('reading')) return;
  const [p, n] = pgPanes();
  pgBuild(n, nextIn(1));
  PG.timer = setTimeout(() => { pgBuild(p, nextIn(-1)); pgHint(); });
}
// once, the first time an article opens on a phone: the next page peeks in, and a word about the swipe
function pgHint() {
  if (localStorage.getItem('feedme.pagerHint') || !$('#rp-next')._id || !document.body.classList.contains('reading')) return;
  lsPut('feedme.pagerHint', '1');
  toast('Swipe sideways for the next article');
  if (calm()) return;
  const w = $('#rpager').clientWidth, peek = (el, at) => el.animate([{ transform: `translate3d(${at}px,0,0)` },
    { transform: `translate3d(${at - 56}px,0,0)`, offset: .45 }, { transform: `translate3d(${at}px,0,0)` }], { duration: 900, delay: 450, easing: 'ease-in-out' });
  PG.hint = [peek($('#rscroll'), 0), peek($('#rp-next'), w)];
}
function pgHintStop() { PG.hint?.forEach(x => x.cancel()); PG.hint = null; }
function bindPager() {
  const pg = $('#rpager'), rs = $('#rscroll'), end = $('#rp-end'), [pv, nx] = pgPanes(), all = [rs, pv, nx];
  // touches that belong to something else: a player, a control, a selection, anything that scrolls sideways itself
  // (wide tables, code, galleries); the edge swipe back keeps its 30px
  const mine = (e, t) => {
    if (t.clientX < 30 || !getSelection().isCollapsed) return false;
    for (let el = e.target; el && el !== rs; el = el.parentElement) {
      if (el.matches('iframe,video,audio,.player,input,textarea,select,[contenteditable]')) return false;
      if (el.scrollWidth > el.clientWidth + 1 && /auto|scroll/.test(getComputedStyle(el).overflowX)) return false;
    }
    return true;
  };
  // lay out the three pages for the current one at x (with reduced motion: crossfade by it); returns the x shown
  const pose = (d, x) => {
    const w = d.w, to = x < 0 ? d.next : d.prev;
    if (!to && x) x = Math.sign(x) * w * (1 - 1 / (Math.abs(x) * .55 / w + 1)); // the end of the list: a rubber band
    if (d.calm) {
      const inc = x < 0 ? nx : pv, out = x < 0 ? pv : nx;
      out.style.opacity = out.style.transform = '';
      if (to) { inc.style.transform = 'translate3d(0,0,0)'; inc.style.opacity = Math.min(1, Math.abs(x) / w * 1.5); }
    } else {
      rs.style.transform = `translate3d(${x}px,0,0)`;
      pv.style.transform = `translate3d(${x - w}px,0,0)`;
      nx.style.transform = `translate3d(${x + w}px,0,0)`;
    }
    if (!to && x) {
      const txt = x < 0 ? 'End of list' : 'Top of list';
      if (end.textContent !== txt) end.textContent = txt;
      end.style.transform = `translate3d(${(d.calm ? w / 2 : x < 0 ? w + x / 2 : x / 2) - 60}px,0,0)`;
      end.style.opacity = Math.min(1, Math.abs(x) / 40);
    } else end.style.opacity = 0;
    return x;
  };
  const rest = () => { for (const el of all) el.style.transform = el.style.opacity = el.style.willChange = ''; end.style.opacity = 0; };
  const paint = () => { PG.raf = 0; const d = PG.drag; if (d?.on) d.shown = pose(d, d.dx); };
  // slide (or fade) to the page in dir, or back if 0; on landing the next page is current as the move ends
  const settle = (d, dir, v) => {
    PG.busy = true;
    const w = d.w, x0 = d.shown || 0, x1 = dir ? -dir * w : 0, side = dir || (x0 < 0 ? 1 : -1);
    let anims;
    if (d.calm) {
      const inc = side > 0 ? nx : pv, o0 = +inc.style.opacity || 0;
      inc.style.opacity = dir ? 1 : 0;
      anims = [inc.animate([{ opacity: o0 }, { opacity: dir ? 1 : 0 }], { duration: 200, easing: 'ease-out' })];
    } else {
      // a spring-like ease, quicker for a flick
      const ms = Math.round(Math.min(280, Math.max(180, Math.abs(x1 - x0) / Math.max(Math.abs(v), .8))));
      anims = [[rs, 0], [pv, -w], [nx, w]].map(([el, at]) => {
        const k = [{ transform: `translate3d(${x0 + at}px,0,0)` }, { transform: `translate3d(${x1 + at}px,0,0)` }];
        el.style.transform = k[1].transform;
        return el.animate(k, { duration: ms, easing: 'cubic-bezier(.22,1,.36,1)' });
      });
    }
    end.style.opacity = 0;
    const id = side > 0 ? d.next : d.prev;
    Promise.all(anims.map(x => x.finished)).then(() => {
      // move, as j / k and Previous / Next do: list selection, mark-read-on-open, the player let go of
      if (dir && nextIn(dir)?.id === id) { haptic('light'); move(dir); }
    }).finally(() => { rest(); PG.busy = false; });
  };
  pg.addEventListener('touchstart', e => {
    PG.drag = null;
    if (PG.busy || e.touches.length > 1 || !isPhone() || !document.body.classList.contains('reading') || !S.selectedId) return;
    const t = e.touches[0];
    if (!mine(e, t)) return;
    pgHintStop();
    // the panes are normally ready; if the list moved on since, build them now, before any movement shows
    const want = [nextIn(-1), nextIn(1)];
    [pv, nx].forEach((p, i) => { if ((p._id || '') !== (want[i]?.id || '')) pgBuild(p, want[i]); });
    PG.drag = { x: t.clientX, y: t.clientY, dx: 0, on: false, prev: want[0]?.id, next: want[1]?.id, pts: [] };
  }, { passive: true });
  pg.addEventListener('touchmove', e => {
    const d = PG.drag; if (!d) return;
    const t = e.touches[0], dx = t.clientX - d.x, dy = t.clientY - d.y;
    if (!d.on) {
      const ax = Math.abs(dx), ay = Math.abs(dy);
      if (e.touches.length > 1) { PG.drag = null; return; }
      if (ax < 10 && ay < 10) { if (ax > ay) e.preventDefault(); return; } // undecided: no sideways scroll meanwhile
      if (ay >= ax) { PG.drag = null; return; } // up or down: the article scrolls, natively
      // sideways: the pager has it. One read of the width, now; from here a frame only writes transforms
      d.on = true; d.x = t.clientX; d.w = pg.clientWidth; d.calm = calm();
      for (const el of all) el.style.willChange = d.calm ? 'opacity' : 'transform';
    }
    e.preventDefault();
    d.dx = t.clientX - d.x;
    d.pts.push([e.timeStamp, d.dx]); if (d.pts.length > 8) d.pts.shift();
    PG.raf ||= requestAnimationFrame(paint);
  }, { passive: false });
  const release = e => {
    const d = PG.drag; PG.drag = null;
    if (!d?.on) return;
    cancelAnimationFrame(PG.raf); PG.raf = 0;
    d.shown = pose(d, d.dx);
    // speed over the last ~100ms (px/ms): a flick turns the page from a short drag, a flick back cancels it
    const p = d.pts, last = p[p.length - 1]; let v = 0;
    for (const q of p) if (last && last[0] - q[0] <= 100 && last[0] > q[0]) { v = (last[1] - q[1]) / (last[0] - q[0]); break; }
    const x = d.dx, dir = x < 0 ? 1 : -1, to = dir > 0 ? d.next : d.prev;
    const fast = Math.abs(v) > .3, go = e.type === 'touchend' && !!to
      && (fast ? Math.sign(v) === Math.sign(x) && Math.abs(x) > 20 : Math.abs(x) > d.w * .4);
    settle(d, go ? dir : 0, v);
  };
  pg.addEventListener('touchend', release); pg.addEventListener('touchcancel', release);
}

/* ---------- actions ---------- */
function selectArticle(id, { fromList = false } = {}) {
  const prev = getItem(S.selectedId);
  const a = getItem(id); if (!a) return;
  ytCancelCountdown();
  if (!YTW.reuseFrame || YTW.reuseFrame.targetVid !== pairRole(a).vid?.video) ytClearReuse();
  const samePairVid = prev && pairRole(prev).vid?.id && pairRole(prev).vid?.id === pairRole(a).vid?.id;
  if (prev && prev.id !== id && pairRole(prev).vid) {
    if (!samePairVid) ytSavePos(prev, true);
    YTW.run = null; clearTimeout(YTW.runTimer); YTW.showSyncBar = false;
    clearTimeout(YTW.handoffRetryTimer); YTW.handoffRetryTimer = 0;
    clearTimeout(YTW.handoffVerifyTimer); YTW.handoffVerifyTimer = 0; YTW.handoffReturn = null;
    ytDoctorStop(); ytYield(false);
  }
  S.selectedId = id;
  if (S.settings.markOnOpen && !a.read) {
    a.read = true; S.sticky.add(id);
    if (a.virtVideo) saveVirtVideo(a);
    else { markDirty(a); syncPairedState(a, { read: true }); }
    scheduleNavOnly();
  }
  $$('#list .item.sel').forEach(el => el.classList.remove('sel'));
  const li = $(`#list .item[data-id="${CSS.escape(id)}"]`);
  if (li) { li.classList.add('sel'); li.classList.replace('unread', 'read'); if (!fromList) li.scrollIntoView({ block: 'nearest' }); }
  if (isPhone() && !document.body.classList.contains('reading')) {
    document.body.classList.add('reading'); miniDup();
    history.pushState({ reader: 1 }, '');
  }
  renderReader();
  $('#rscroll').scrollTop = 0; $('#rtop').classList.remove('show');
  // on a phone the article covers the list: VoiceOver (and the keyboard) start at its title
  if (isPhone()) { a11yLayers(); $('#rbody .post h1')?.focus({ preventScroll: true }); }
}
let navQueued = false;
function scheduleNavOnly() { if (navQueued) return; navQueued = true; requestAnimationFrame(() => { navQueued = false; renderNav(); }); }

// focus an element now, or on the next frame if it can't take it yet (it stopped being inert in this same task)
function focusSoon(el) {
  if (!el) return;
  el.focus({ preventScroll: true });
  if (document.activeElement !== el) requestAnimationFrame(() => { if (el.isConnected) el.focus({ preventScroll: true }); });
}
function closeReader() {
  ytClearActive(true);
  const was = document.body.classList.contains('reading');
  document.body.classList.remove('reading'); miniDup(); a11yLayers(); // the list isn't inert now, so it can take the focus
  doctorSync(true);
  // VoiceOver (and the keyboard) carry on from the article that was open
  if (was && isPhone() && S.selectedId) focusSoon($(`#list .item[data-id="${CSS.escape(S.selectedId)}"] > .inner`));
}
// VoiceOver reaches only what's on screen: the drawer when it's hidden, the reader while it's off to the side on a
// phone, and whatever is behind the open drawer or the full-screen player are inert
function a11yLayers() {
  const b = document.body.classList, narrow = isNarrow(), phone = isPhone(), np = b.contains('np-open');
  const drawer = narrow && b.contains('drawer-open'), reading = phone && b.contains('reading'), shows = b.contains('shows-view');
  $('#sidebar').inert = np || (narrow && !drawer);
  $('#listpane').inert = np || drawer || reading;
  $('#reader').inert = np || drawer || (phone && !reading) || (!phone && shows);
  $('#mini').inert = np || drawer;
}
function goBack() { const r = history.state?.reader; closeReader(); if (r) history.back(); }
addEventListener('popstate', () => { if (npPopped()) return; if (document.body.classList.contains('reading')) closeReader(); });

function move(dir, unreadOnly = false) {
  let a = nextIn(dir, S.selectedId, unreadOnly);
  if (!a && !S.selectedId && S.list.length) a = getItem(S.list[dir > 0 ? 0 : S.list.length - 1]);
  if (!a) { if (unreadOnly) toast('No more unread articles here'); return; }
  const idx = S.list.indexOf(a.id);
  if (idx >= S.listLimit) { S.listLimit = idx + 50; renderList(); }
  const inList = $('#list').contains(document.activeElement);
  selectArticle(a.id);
  // the keyboard's focus follows j / k when it's in the list, so Space and Enter act on the article now open
  if (inList) $(`#list .item[data-id="${CSS.escape(a.id)}"] > .inner`)?.focus({ preventScroll: true });
}
function toggleRead(a = getItem(S.selectedId)) {
  if (!a) return;
  a.read = !a.read; S.sticky.add(a.id);
  if (a.virtVideo) saveVirtVideo(a);
  else { markDirty(a); syncPairedState(a, { read: a.read }); }
  updateItem(a); updateReaderBar(); renderNav();
}
function toggleStar(a = getItem(S.selectedId)) {
  if (!a) return;
  if (a.virtVideo) { toast('Subscribe to the channel to star videos'); return; }
  a.starred = !a.starred; markDirty(a); updateItem(a); updateReaderBar(); renderNav(); starChanged(a);
  haptic(a.starred ? 'medium' : 'light');
  toast(a.starred ? 'Starred' : 'Removed from starred');
}
// a tap of the iPhone's haptic engine, in the app only: light / medium / success / selection
const haptic = style => { if (nativeHas('haptics')) native.call('haptic', { style }).catch(() => {}); };
function setItemsRead(items, read) {
  for (const a of items) {
    a.read = read;
    if (a.virtVideo) saveVirtVideo(a);
    else { markDirty(a); syncPairedState(a, { read }); }
  }
}
function markRead(items, { kept = 0, actionLabel = '', onAction = null } = {}) {
  items = items.filter(a => !a.read);
  const note = kept ? ` · ${kept} new kept` : '';
  if (!items.length) return toast(kept ? `${kept} new article${kept === 1 ? '' : 's'} kept unread` : 'Nothing unread here');
  setItemsRead(items, true);
  haptic('success');
  S.sticky.clear(); renderNav(); renderList(); updateReaderBar();
  const label = actionLabel || 'Undo';
  const fn = onAction || (() => { setItemsRead(items, false); renderNav(); renderList(); updateReaderBar(); });
  toast(`Marked ${items.length} as read${note}`, label, fn);
}
// the view's unread articles, less the ones that arrived this session and haven't been on screen yet (SEEN).
// From the button at the end of the list (btn) the rows go with a little flourish first.
let clearing = false, caughtIn = false;
async function markAllRead(btn) {
  if (clearing) return;
  const un = visibleArticles().filter(a => !a.read), items = un.filter(a => SEEN.has(a.id)), kept = un.length - items.length;
  if (S.mode === 'all' && modeScopeActive() && items.length) {
    const arts = items.filter(a => itemKind(a) === 'article');
    const shows = items.filter(a => itemKind(a) !== 'article');
    if (arts.length && shows.length) {
      const ok = await askConfirm({
        title: `Mark ${arts.length} article${arts.length === 1 ? '' : 's'} as read?`,
        body: `This keeps ${shows.length} episode${shows.length === 1 ? '' : 's'} and video${shows.length === 1 ? '' : 's'} unread.`,
        confirmLabel: `Mark ${arts.length} article${arts.length === 1 ? '' : 's'}`,
      });
      if (!ok) return;
      markRead(arts, {
        kept,
        actionLabel: 'Mark shows too',
        onAction: () => markRead(shows),
      });
      return;
    }
  }
  if (!btn?.isConnected || !items.length) return markRead(items, { kept });
  clearing = true;
  const gone = S.settings.filter === 'unread' && S.view.type !== 'starred';
  clearRows(items, btn, { kept, gone }).finally(() => {
    clearing = false;
    if (gone && !kept) caughtIn = true;
    markRead(items, { kept });
    if (gone && !kept) $('#list').scrollTop = 0;
  });
}
// the rows on screen lift away one after another as their unread dots pop, then a centered check card bursts confetti
// (~0.85s) so the cleared viewport never flashes blank. Only transform and opacity move; clearing _h forces patchHTML
// to replace mutated nodes instead of reusing leftover animation/done state. Reduce Motion: a plain fade.
function clearRows(items, btn, { kept = 0, gone = true } = {}) {
  const ul = $('#list'), ids = new Set(items.map(a => a.id)), top = ul.getBoundingClientRect().top, bottom = top + ul.clientHeight;
  const onScreen = el => { const r = el.getBoundingClientRect(); return r.bottom > top && r.top < bottom; };
  // hide earlier sticky headers pinned behind the frontmost one so they don't ghost through as it fades
  const stuck = gone ? $$('.ghead', ul).filter(el => el.getBoundingClientRect().top <= top + 1) : [];
  stuck.slice(0, -1).forEach(el => { delete el._h; el.style.visibility = 'hidden'; });
  const rows = $$('.item, .ghead', ul).filter(el => onScreen(el) && (el.matches('.item') ? ids.has(el.dataset.id)
    : gone && el.style.visibility !== 'hidden' && S.groups.get(el.dataset.g)?.items.every(a => a.read || ids.has(a.id))));
  const wait = ms => new Promise(r => setTimeout(r, ms));
  const endLi = btn.parentElement;
  rows.forEach(el => delete el._h);
  if (endLi) delete endLi._h;
  if (!btn.animate || matchMedia('(prefers-reduced-motion: reduce)').matches) {
    rows.forEach(el => { el.style.transition = 'opacity .2s'; el.style.opacity = gone ? 0 : .5; });
    if (gone && endLi) { endLi.style.transition = 'opacity .2s'; endLi.style.opacity = 0; }
    return wait(220);
  }
  const step = rows.length ? Math.min(32, 260 / rows.length) : 0, ease = 'cubic-bezier(.4,0,.2,1)';
  rows.forEach((el, i) => {
    const d = 20 + i * step;
    el.style.setProperty('--d', d + 'ms'); el.classList.add('popdot');
    el.animate(gone ? [{ opacity: 1, transform: 'none' }, { opacity: 0, transform: 'translateY(-14px) scale(.96)' }] : [{ opacity: 1 }, { opacity: .5 }],
      { duration: 240, delay: d + 60, easing: ease, fill: 'forwards' });
  });
  const end = rows.length ? 80 + (rows.length - 1) * step + 240 : 0;
  // bring the burst in as rows clear (≤320ms) so the viewport never sits blank waiting for the last row
  return wait(Math.max(0, Math.min(320, end - 240))).then(() => {
    const host = gone ? $('#listpane') : null;
    let burst = null;
    const burstConfetti = target => {
      const css = getComputedStyle(document.documentElement), cols = ['--accent', '--star', '--accent-inv', '--muted'].map(v => css.getPropertyValue(v).trim() || 'currentColor');
      for (let i = 0; i < 14; i++) {
        const c = document.createElement('i'), a = i / 14 * Math.PI * 2 + Math.random() * .4, r = 42 + Math.random() * 34;
        c.style.background = cols[i % cols.length]; target.append(c);
        c.animate([{ transform: 'translate(-50%,-50%) scale(1)', opacity: 1 },
          { transform: `translate(calc(-50% + ${Math.cos(a) * r * 1.6}px), calc(-50% + ${Math.sin(a) * r}px)) rotate(${200 + i * 40}deg) scale(.4)`, opacity: 0 }],
          { duration: 520, easing: 'cubic-bezier(.2,.8,.2,1)', fill: 'forwards' });
      }
    };
    if (host) {
      if (endLi) endLi.animate([{ opacity: 1 }, { opacity: 0, transform: 'scale(.9)' }], { duration: 160, easing: ease, fill: 'forwards' });
      burst = document.createElement('div');
      burst.className = 'clear-burst'; burst.setAttribute('aria-hidden', 'true');
      burst.innerHTML = `<div class="cb-pill"><span class="cb-ic">${ic('check')}</span><b>${kept ? 'Caught up' : 'All caught up'}</b>${kept ? `<small>${kept} new kept above</small>` : ''}</div>`;
      host.append(burst);
      const pill = burst.firstElementChild;
      pill.animate([{ opacity: 0, transform: 'scale(.86)' }, { opacity: 1, transform: 'scale(1.04)' }, { opacity: 1, transform: 'none' }], { duration: 300, easing: ease, fill: 'forwards' });
      burstConfetti(pill);
    } else {
      btn.classList.add('done'); btn.innerHTML = ic('check') + '<span>Done</span>';
      btn.animate([{ transform: 'scale(.86)' }, { transform: 'scale(1.08)' }, { transform: 'none' }], { duration: 320, easing: ease });
      burstConfetti(btn);
    }
    return wait(420).finally(() => burst?.remove());
  });
}
function openOriginal(a = getItem(S.selectedId)) { if (a?.home && !a.home.share) homeOpen(a.link); else if (pairRole(a).vid) ytOpenApp(a); else if (safeUrl(a?.link)) window.open(safeUrl(a.link), '_blank', 'noopener'); }
async function share(a = getItem(S.selectedId)) {
  if (!a?.link) return;
  // in the app: the system share sheet, shown by the app (the same one as everywhere else on the iPhone)
  if (nativeHas('share') && /^https?:/i.test(a.link)) return native.call('share', { url: a.link, title: a.title || '' }).catch(() => {});
  try { await navigator.clipboard.writeText(a.link); toast('Link copied'); } catch { toast(a.link); }
}

// the extracted page is shown when the reader asked for it, or by default when it was saved for offline reading
const fullShown = a => !!a.full && (a.showFull ?? !!a.offline);
async function loadFull(a) {
  const result = await fetchText(a.link, t => {
    if (/^\s*[{[]/.test(t) || !/<(html|body|p|article)[\s>]/i.test(t)) throw new Error('Not a web page');
    return t;
  });
  const ex = extractArticle(result, a.link);
  if (!ex || ex.words < 60) throw new Error("Couldn't find the article text on that page");
  return ex;
}
async function toggleFull(a = S.articles.get(S.selectedId)) {
  if (!a?.link) return;
  if (a.full) { a.showFull = !fullShown(a); renderReader(); updateReaderBar(); return; }
  const fb = $('#btn-full'); fb.classList.add('spin');
  $$('[data-act=full]').forEach(b => { b.disabled = true; b.textContent = 'Loading…'; });
  try {
    const ex = await loadFull(a);
    a.full = ex.html; a.fullWords = ex.words; a.showFull = true; markDirty(a);
    if (a.id === S.selectedId) renderReader();
  } catch (e) {
    toast(e.message || 'Could not load the article');
    if (a.id === S.selectedId) renderReader();
  } finally { fb.classList.remove('spin'); }
}

function extractArticle(html, url) {
  const doc = new DOMParser().parseFromString(html, 'text/html');
  doc.querySelectorAll('script,style,noscript,nav,header,footer,aside,form,button,svg,[role=navigation],[role=complementary],[aria-hidden=true],.share,.social,.related,.comments,#comments,.newsletter,.ad,.ads,.advert,.advertisement,.sidebar,.subscribe,.promo,[class*="paywall-"],[class*="consumer-marketing"],.hide-caption,.toggle-caption,.credit-caption>span.credit').forEach(e => e.remove());
  // Condé Nast's "Subscribe Today" sign-off is an ordinary paragraph linking to its offers page
  doc.querySelectorAll('a[href*="/v2/offers/"]').forEach(a => (a.closest('p') || a).remove());
  const sels = ['[itemprop=articleBody]', '.article-body', '.article__body', '.article-content', '.entry-content', '.post-content', '.post-body', '.story-body', '.c-entry-content', '.body-text', '.content-body', '#storytext', 'article', 'main', '[role=main]'];
  let best = null;
  for (const s of sels) {
    // Some sites (Wired and other Condé Nast pages) split the story across several body containers with ads in between: keep them all, in order.
    const all = [...doc.querySelectorAll(s)].filter(el => el.querySelector('p') && el.textContent.trim().length > 80);
    const parts = /^(article|main|\[role=main\])$/.test(s) ? all.sort((x, y) => y.textContent.length - x.textContent.length).slice(0, 1)
      : all.filter(el => !all.some(o => o !== el && o.contains(el)));
    if (!parts.length) continue;
    let el = parts[0];
    if (parts.length > 1) { el = doc.createElement('div'); parts.forEach(x => el.append(...x.childNodes)); }
    if (el.querySelectorAll('p').length >= 3 && el.textContent.trim().length > 600) { best = el; break; }
  }
  if (!best) {
    const score = new Map();
    doc.querySelectorAll('p').forEach(p => { const l = p.textContent.trim().length; if (l > 60 && p.parentElement) score.set(p.parentElement, (score.get(p.parentElement) || 0) + l); });
    best = [...score].sort((x, y) => y[1] - x[1])[0]?.[0];
  }
  if (!best) return null;
  const h1 = best.querySelector('h1'); if (h1) h1.remove();
  tidyLead(best, doc.querySelector('meta[property="og:title"]')?.content || doc.title);
  return sanitize(best.innerHTML, url);
}
// Pages put their own chrome above the story, inside the part that's extracted: bylines, dates ("Published 2 hours
// ago"), share / save / read-later buttons, breadcrumbs and the title again. Before the first real paragraph, short
// blocks that are marked as that (by class, id, data-testid / data-component or itemprop), and short non-paragraph
// blocks that say it ("By …", "Published …", a <time>), go. Never touched: pictures, video, embeds and anything holding
// one, figures and captions, line breaks and rules, paragraphs and headings that aren't marked as chrome (a lede that
// starts "By the end of the day…" stays), and everything after the story starts. A block repeated right after itself
// (the same standfirst for phones and for desktops) goes once. Checked by scripts/check-extract.mjs.
function tidyLead(root, title) {
  const words = el => (el.textContent.match(/\S+/g) || []).length;
  const first = [...root.querySelectorAll('p')].find(p => words(p) >= 20 && !p.closest('figure,figcaption'));
  if (!first) return;
  const before = el => !!(el.compareDocumentPosition(first) & Node.DOCUMENT_POSITION_FOLLOWING) && !el.contains(first);
  const MEDIA = 'img,picture,source,video,audio,iframe,embed,object,svg,canvas,figure,figcaption,br,hr';
  // whole words of class names and ids, so "candidate-list" or "live-update" aren't dates
  const META = /\b(by-?line|bylines?|authors?|author-name|contributors?|dateline|timestamp|time-stamp|published|publish-date|pubdate|date|dates|share|sharing|social|save|bookmark|read-later|breadcrumbs?|kicker|eyebrow|attribution|article-meta|post-meta|entry-meta|metadata)\b/i;
  const SAYS = /^(by\b|published|updated|posted|last updated|share\b|save\b|copied|comments?\b|read later|listen\b|attribution|figure caption\b)/i;
  const PROSE = /^(P|H[1-6]|BLOCKQUOTE|LI|DD|DT|TD|TH|PRE|FIGCAPTION|CAPTION)$/;
  const BLOCK = /^(P|DIV|SECTION|H[2-6]|BLOCKQUOTE|HEADER|ASIDE)$/;
  const norm = t => t.replace(/\s+/g, ' ').trim().toLowerCase();
  const t0 = norm(title || '').replace(/\s*[|–—-]\s*[^|–—-]+$/, '');
  for (const el of [...root.querySelectorAll('*')]) {
    if (!root.contains(el) || !before(el) || el.matches(MEDIA) || el.querySelector(MEDIA) || el.closest('figure,picture')) continue;
    const n = words(el), text = norm(el.textContent);
    // a name or a date inside a sentence that stays (an author's note) is part of that sentence
    if (/^(A|SPAN|B|STRONG|EM|I|TIME|ABBR|SMALL)$/.test(el.tagName) && words(el.parentElement) > n + 4) continue;
    const attrs = `${el.className} ${el.id} ${el.getAttribute('data-testid') || ''} ${el.getAttribute('data-component') || ''} ${el.getAttribute('itemprop') || ''}`;
    const marked = n <= 16 && META.test(attrs);
    const says = n <= 16 && !PROSE.test(el.tagName) && !el.closest('p,h1,h2,h3,h4,h5,h6,blockquote')
      && (el.tagName === 'TIME' || !!el.querySelector('time') || SAYS.test(text) || (t0.length > 12 && (text.startsWith(t0) || text.includes(' ' + t0))));
    const prev = el.previousElementSibling;
    const repeat = n >= 4 && BLOCK.test(el.tagName) && prev && BLOCK.test(prev.tagName) && norm(prev.textContent) === text;
    const empty = !n && !PROSE.test(el.tagName) && !el.children.length;
    if (marked || says || repeat || empty) el.remove();
  }
}

/* ---------- theme ---------- */
const darkMQ = matchMedia('(prefers-color-scheme: dark)');
function applyTheme() {
  const s = S.settings;
  const t = s.theme === 'auto' ? (darkMQ.matches ? 'dark' : 'light') : s.theme;
  document.documentElement.dataset.theme = t;
  const st = document.documentElement.style;
  st.setProperty('--fs', `calc(${s.fontSize}px + var(--fa))`); // the reader's own size, plus the iPhone's text size in the app
  st.setProperty('--rfont', s.readerFont === 'sans' ? 'var(--ui)' : 'var(--serif)');
  st.setProperty('--measure', { narrow: '58ch', normal: '68ch', wide: '84ch' }[s.width] || '68ch');
  document.body.classList.toggle('menu-br', s.menuPos === 'br');
  $('meta[name=theme-color]').content = getComputedStyle(document.documentElement).getPropertyValue('--bg').trim();
  // the app: the status bar follows the theme chosen here (Auto follows the iPhone, as the page does)
  if (nativeHas('theme')) native.call('theme', { style: s.theme === 'auto' ? 'auto' : t === 'dark' ? 'dark' : 'light' }).catch(() => {});
}
darkMQ.addEventListener?.('change', applyTheme);

/* ---------- dialogs ---------- */
function openDrawer() { document.body.classList.add('drawer-open'); a11yLayers(); ($('#nav .nav-item.active') || $('#nav .nav-item'))?.focus({ preventScroll: true }); }
function closeDrawer() {
  if (!document.body.classList.contains('drawer-open')) return;
  const inside = $('#sidebar').contains(document.activeElement);
  document.body.classList.remove('drawer-open'); a11yLayers();
  if (inside) $('#btn-menu').focus({ preventScroll: true });
}

/* ---------- rich Add Feed discovery & search ---------- */
const ADD = { gen: 0, query: '', tab: 'all', topic: 'All', results: [], items: new Map(), pending: new Set(), loading: false, state: '', pv: null, newFolder: false };
let addCatalogCache = null;
function addCatalog() {
  if (addCatalogCache) return addCatalogCache;
  try {
    addCatalogCache = JSON.parse($('#starter-feeds').textContent).flatMap(t => t.feeds.map(f => ({
      title: f.title,
      url: f.url,
      siteUrl: f.siteUrl || '',
      desc: f.desc || '',
      topic: t.topic,
      kind: f.podcast ? 'podcast' : YT_FEED_RE.test(f.url) ? 'youtube' : 'site',
    })));
  } catch { addCatalogCache = []; }
  return addCatalogCache;
}
function addSyncActionBtn() {
  if (!$('#add-pick').hidden) pickCount();
  const q = $('#add-url').value.trim();
  $('#add-clear').hidden = !q;
  // Paste shows while the field is empty (iOS asks with its own Paste bubble, so nothing is read unasked)
  $('#add-paste').hidden = !!q || !navigator.clipboard?.readText;
  $('#add-go').textContent = q && !looksLikeUrl(q) ? 'Search' : 'Find';
}
// One state of the Add sheet at a time: 'browse' (suggestions and popular feeds), 'search' (results for a name),
// 'preview' (one feed, before subscribing), 'pick' (a site with several feeds) or 'error'
// (the folder row lives in whichever state shows; it's parked outside them before one is redrawn, or it'd go too)
const parkFold = () => { const b = $('#add-fold'); if (b && b.parentElement !== $('#add-body')) $('#add-body').prepend(b); };
function addShow(state) {
  ADD.state = state;
  parkFold();
  $('#add-browse').hidden = state !== 'browse';
  $('#add-search-wrap').hidden = state !== 'search';
  $('#add-preview').hidden = state !== 'preview';
  $('#add-pick').hidden = state !== 'pick';
  $('#add-errbox').hidden = state !== 'error';
  if (state !== 'pick') $('#add-pick').innerHTML = '';
  renderAddFolders();
}
const parsedKind = (p, url) => YT_FEED_RE.test(url || '') || p?.items?.some(i => i.video) ? 'youtube' : p?.items?.some(i => i.audio) ? 'podcast' : 'site';
const kindName = k => k === 'podcast' ? 'Podcast' : k === 'youtube' ? 'Video' : 'Article';
const kindPill = k => `<span class="add-pill${k === 'podcast' ? ' pod' : k === 'youtube' ? ' yt' : ''}">${kindName(k)}</span>`;
function addArtHtml(art, kind) {
  const safeArt = toHttps(safeUrl(art || '')), yt = kind === 'youtube' ? ' yt' : '';
  return safeArt ? `<img class="add-art${yt}" src="${esc(safeArt)}" data-k="${kind}" alt="" loading="lazy" referrerpolicy="no-referrer">`
    : `<span class="add-art-l${yt}" aria-hidden="true">${ic(kind === 'podcast' ? 'headphones' : kind === 'youtube' ? 'tv' : 'doc')}</span>`;
}
const skelRows = n => Array.from({ length: n }, () => `<li class="skel-row" aria-hidden="true"><span class="skel"></span><span class="at"><span class="skel" style="width:62%;height:13px"></span><span class="skel" style="width:40%;height:10px"></span></span></li>`).join('');
// a feed's own page before subscribing: what it is, its newest items, a folder, Subscribe
function showAddPreview(found, { from = '', item = null } = {}) {
  ADD.pv = { found, from, item };
  const p = found.parsed, kind = item?.kind || parsedKind(p, found.url);
  const latest = [...(p.items || [])].sort((a, b) => (b.date || 0) - (a.date || 0)).slice(0, 3);
  const n = p.items?.length || 0, unit = kind === 'podcast' ? 'episode' : kind === 'youtube' ? 'video' : 'article';
  const desc = p.desc ? new DOMParser().parseFromString(p.desc, 'text/html').body.textContent.trim() : '';
  const title = p.title || item?.title || host(found.url), has = alreadySubscribed(found.url);
  parkFold();
  $('#add-preview').innerHTML = (from ? `<button type="button" class="add-back" data-aback>${ic('back')}${from === 'search' ? 'Results' : 'Suggestions'}</button>` : '')
    + `<section class="pv" aria-labelledby="pv-title"><div class="pv-head">${addArtHtml(p.art || item?.art, kind)}<div class="at"><h3 id="pv-title">${esc(title)}</h3>`
    + `<small>${esc(host(p.link || found.url))}${p.author ? ' · ' + esc(p.author) : ''}</small>`
    + `<span class="add-meta">${kindPill(kind)}<span>${n} ${unit}${n === 1 ? '' : 's'}${latest[0]?.date ? ' · newest ' + agoSpoken(latest[0].date) : ''}</span></span></div></div>`
    + (desc ? `<p class="pv-desc">${esc(desc)}</p>` : '')
    + (latest.length ? `<div class="pv-lh" id="pv-lh">Latest</div><ul class="pv-latest" aria-labelledby="pv-lh">${latest.map(i => `<li><span>${esc(i.title || 'Untitled')}</span>${i.date ? `<small>${ago(i.date)}</small>` : ''}</li>`).join('')}</ul>` : '')
    + `<div data-fold></div>`
    + (has ? `<button type="button" class="btn big" disabled>${ic('check')}Already in your feeds</button>`
      : `<button type="button" class="btn primary big" id="add-sub">Subscribe</button>`)
    + `</section>`;
  if (!$('#add-folder').value && item?.defaultFolder && folderNames().includes(item.defaultFolder)) $('#add-folder').value = item.defaultFolder;
  addShow('preview');
  $('#add-body').scrollTop = 0;
  announce(`${title}. ${kindName(kind)}, ${n} ${unit}${n === 1 ? '' : 's'}`);
}
function addPreviewSkeleton(what) {
  parkFold();
  $('#add-preview').innerHTML = `<section class="pv" aria-busy="true"><div class="pv-head"><span class="skel" style="width:calc(68px*var(--sc));height:calc(68px*var(--sc));border-radius:14px;flex:none"></span><div class="at"><span class="skel" style="width:70%;height:18px"></span><span class="skel" style="width:45%;height:12px;margin-top:6px"></span></div></div>`
    + `<ul class="pv-latest">${'<li><span class="skel" style="height:13px"></span></li>'.repeat(3)}</ul></section>`
    + `<p class="hint add-status" role="status">Looking for a feed at ${esc(what)}…</p>`;
  addShow('preview');
}
// what went wrong, in words, and what to try next
function showAddError(err, raw) {
  const m = err?.message || 'Something went wrong', u = /^https?:\/\//i.test(raw) ? raw : 'https://' + raw;
  const h = host(u);
  const isLocal = !h || /^(\d+\.){3}\d+$|^\[[\da-f:]+\]$|^localhost$/i.test(h);
  const name = isLocal ? '' : (h.includes('.') ? h.split('.').slice(-2, -1)[0] : h);
  let title = "Couldn't add that", msg = m, tries = [];
  const acts = [];
  if (/already subscribed/i.test(m)) {
    const f = S.feeds.find(f => pairNormFeedUrl(f.url) === pairNormFeedUrl(u)) || S.feeds.find(f => h && host(f.siteUrl || f.url) === h);
    title = 'Already in your feeds'; msg = f ? `You follow ${f.title}.` : 'You already follow this feed.';
    if (f) acts.push(`<button type="button" class="btn primary" data-aopen="${esc(f.id)}">Show it</button>`);
  } else if (/couldn't find a feed|not a valid feed/i.test(m)) {
    title = 'No feed at that address'; msg = `${h || raw} doesn't seem to publish a feed Feed Me can read.`;
    tries = ["Try the site's home page: Feed Me looks for its feed there", 'Or search for it by name'];
  } else if (/network|timed out|offline/i.test(m)) {
    title = "Couldn't reach that site"; msg = navigator.onLine === false ? "You're offline." : `${h || raw} didn't answer.`;
    tries = ['Check your connection', 'Check the address for typos'];
    acts.push(`<button type="button" class="btn" data-aretry>Try again</button>`);
  } else if (/^HTTP (\d+)/.test(m)) {
    const code = +m.slice(5, 8);
    title = code === 404 || code === 410 ? "That page doesn't exist" : "The site didn't answer"; msg = `${h} said ${m}.`;
    tries = ['Check the address for typos', "Try the site's home page instead"];
  }
  if (name && !/already/i.test(title)) acts.push(`<button type="button" class="btn${acts.length ? '' : ' primary'}" data-asearch="${esc(name)}">${ic('search')}Search “${esc(name)}”</button>`);
  $('#add-err-t').textContent = title;
  $('#add-err').textContent = msg;
  $('#add-err-try').innerHTML = tries.map(t => `<li>${esc(t)}</li>`).join('');
  $('#add-err-try').hidden = !tries.length;
  $('#add-err-acts').innerHTML = acts.join('');
  addShow('error');
  haptic('error');
}
async function subscribeFromPreview() {
  const pv = ADD.pv, btn = $('#add-sub'); if (!pv || !btn) return;
  btn.disabled = true; btn.textContent = 'Subscribing…';
  try {
    const { feed, n } = subscribeFound(pv.found, $('#add-folder').value);
    if (S.view.type !== 'feed' && S.mode !== 'all') { S.mode = S.settings.mode = autoModeForFeed(feed); saveSettings(); }
    render();
    $('#dlg-add').close();
    setView({ type: 'feed', id: feed.id });
    haptic('success');
    toast(`Subscribed to ${feed.title} · ${n} item${n === 1 ? '' : 's'}`, 'Add another', () => openAdd('', { folder: feed.folder || '' }));
  } catch (err) { btn.disabled = false; btn.textContent = 'Subscribe'; showAddError(err, pv.found.url); }
}
function setAddNotice(msg, pairFeedId = '') {
  const el = $('#add-notice'); if (!el) return;
  if (!msg) { el.hidden = true; el.innerHTML = ''; return; }
  el.innerHTML = `<span>${esc(msg)}</span>` + (pairFeedId ? `<button type="button" class="btn" data-apair="${esc(pairFeedId)}">Pair…</button>` : '');
  el.hidden = false;
  announce(msg);
}
// The folder row goes where the choice matters: in the preview, the picker and above results (and in suggestions
// only when one is already chosen, e.g. Add from a folder's view). New… opens a field for a folder that isn't there.
function renderAddFolders() {
  const wrap = $('#add-fchips'), box = $('#add-fold'), inp = $('#add-folder'); if (!wrap) return;
  const cur = cleanName(inp.value), names = [...new Set(S.feeds.map(f => (f.folder || '').trim()).filter(Boolean))].sort((a, b) => a.localeCompare(b));
  const isNew = !!cur && !names.includes(cur) || ADD.newFolder;
  wrap.innerHTML = `<button type="button" class="add-chip${!cur && !isNew ? ' on' : ''}" data-afolder="" aria-pressed="${!cur && !isNew}">None</button>`
    + names.map(n => `<button type="button" class="add-chip${n === cur ? ' on' : ''}" data-afolder="${esc(n)}" aria-pressed="${n === cur}">${esc(n)}</button>`).join('')
    + `<button type="button" class="add-chip${isNew ? ' on' : ''}" data-afolder-new aria-pressed="${isNew}">${ic('plus')}New…</button>`;
  inp.hidden = !isNew;
  const st = ADD.state, spot = st === 'preview' ? $('#add-preview [data-fold]') : st === 'pick' ? $('#add-pick [data-fold]')
    : st === 'search' ? $('#add-search-wrap') : st === 'browse' && cur ? $('#add-browse') : null;
  box.hidden = !spot;
  if (!spot) return;
  if (st === 'search' || st === 'browse') { if (spot.firstElementChild !== box) spot.prepend(box); }
  else if (box.parentElement !== spot) spot.append(box);
}
// a row in Results or Popular: the row opens its preview; the round + subscribes straight away
function addCardHtml(item, key) {
  const norm = pairNormFeedUrl(item.feedUrl);
  const followed = alreadySubscribed(item.feedUrl);
  const pending = !followed && norm && ADD.pending.has(norm);
  const kind = item.kind || 'site';
  const sub = item.subtitle || host(item.siteUrl || item.feedUrl);
  const extra = item.extra ? `<span>${esc(item.extra)}</span>` : '';
  const btn = followed
    ? `<button type="button" class="add-plus done" disabled aria-label="${esc('Following ' + item.title)}">${ic('check')}</button>`
    : pending
      ? `<button type="button" class="add-plus busy" disabled aria-label="Subscribing">${ic('refresh')}</button>`
      : `<button type="button" class="add-plus" data-afollow="${esc(key)}" aria-label="${esc('Subscribe to ' + item.title)}">${ic('plus')}</button>`;
  return `<li class="add-card"><button type="button" class="add-open" data-aprev="${esc(key)}" aria-label="${esc(`${item.title}, ${kindName(kind)}. Preview`)}">${addArtHtml(item.art, kind)}<span class="at"><b>${esc(item.title)}</b><small>${esc(sub)}</small><span class="add-meta">${kindPill(kind)}${extra}</span></span></button>${btn}</li>`;
}
// The kinds of thing the field takes, as examples to tap
const ADD_TRY = [['theverge.com', 'A website'], ['Hard Fork', 'A podcast by name'], ['@veritasium', 'A YouTube channel'], ['reddit.com/r/books', 'A subreddit']];
function renderAddBrowse() {
  $('#add-try').innerHTML = ADD_TRY.map(([q, what]) => `<button type="button" class="add-chip" data-atry="${esc(q)}" aria-label="${esc(`${what}: ${q}`)}">${esc(q)}</button>`).join('');
  const cat = addCatalog();
  const topics = ['All', ...new Set(cat.map(x => x.topic))];
  if (!topics.includes(ADD.topic)) ADD.topic = 'All';
  $('#add-topics').innerHTML = topics.map(t => `<button type="button" class="add-chip${t === ADD.topic ? ' on' : ''}" data-atopic="${esc(t)}" aria-pressed="${t === ADD.topic}">${esc(t)}</button>`).join('');
  let list;
  if (ADD.topic === 'All') {
    // Round-robin across topics (starting with News, Podcasts, Videos, Technology…) so all formats show immediately
    const byTopic = new Map();
    for (const f of cat) {
      const arr = byTopic.get(f.topic) || [];
      if (arr.length < 2) { arr.push(f); byTopic.set(f.topic, arr); }
    }
    const order = ['News', 'Podcasts', 'Videos', 'Technology', 'Science', 'Essays', 'Design & Culture', 'Sports'];
    const ordered = [...order.filter(t => byTopic.has(t)), ...[...byTopic.keys()].filter(t => !order.includes(t))];
    list = [];
    for (let round = 0; round < 2; round++) {
      for (const t of ordered) { const f = byTopic.get(t)?.[round]; if (f) list.push(f); }
    }
  } else {
    list = cat.filter(x => x.topic === ADD.topic);
  }
  $('#add-catlist').innerHTML = list.map((f, i) => {
    const key = 'cat:' + i + ':' + f.url;
    ADD.items.set(key, { feedUrl: f.url, title: f.title, subtitle: f.desc || host(f.siteUrl || f.url), siteUrl: f.siteUrl, kind: f.kind, defaultFolder: f.topic, extra: ADD.topic === 'All' ? f.topic : '' });
    return addCardHtml(ADD.items.get(key), key);
  }).join('');
}
function renderAddResults() {
  const all = ADD.results;
  const countsByKind = {
    all: all.length,
    podcast: all.filter(x => x.kind === 'podcast').length,
    youtube: all.filter(x => x.kind === 'youtube').length,
    site: all.filter(x => x.kind === 'site').length,
  };
  const tabs = [
    ['all', 'All'],
    ['podcast', 'Podcasts'],
    ['youtube', 'YouTube'],
    ['site', 'Sites'],
  ];
  // the filters appear once there's something to filter
  $('#add-tabs').hidden = !all.length;
  $('#add-tabs').innerHTML = tabs.map(([id, label]) => {
    const n = countsByKind[id];
    const on = ADD.tab === id;
    return `<button type="button" class="add-chip${on ? ' on' : ''}" role="tab" aria-selected="${on}" data-atab="${id}">${label}${n ? ` (${n})` : ''}</button>`;
  }).join('');
  const shown = ADD.tab === 'all' ? all : all.filter(x => x.kind === ADD.tab);
  if (ADD.loading) {
    $('#add-status').textContent = all.length ? `${all.length} so far — still searching…` : 'Searching podcasts, YouTube and sites…';
  } else if (!shown.length) {
    $('#add-status').textContent = all.length
      ? `No ${ADD.tab === 'podcast' ? 'podcasts' : ADD.tab === 'youtube' ? 'YouTube channels' : 'sites'} matched. Try All, or paste a web address.`
      : `Nothing found for “${ADD.query}”. Try another name, or paste the site's, YouTube or Apple Podcasts address.`;
  } else {
    $('#add-status').textContent = `${shown.length} result${shown.length === 1 ? '' : 's'} for “${ADD.query}”`;
  }
  $('#add-results').innerHTML = shown.map((item, i) => {
    const key = 'res:' + i + ':' + item.feedUrl;
    ADD.items.set(key, item);
    return addCardHtml(item, key);
  }).join('') + (ADD.loading ? skelRows(shown.length ? 1 : 4) : '');
  $('#add-results').hidden = !shown.length && !ADD.loading;
}
async function addSearchWikidata(query) {
  const u = `https://www.wikidata.org/w/api.php?action=wbsearchentities&language=en&format=json&origin=*&limit=6&search=${encodeURIComponent(query)}`;
  const result = await fetchText(u, t => JSON.parse(t));
  const ids = (result?.search || []).map(h => h.id).filter(id => /^Q\d+$/.test(id || ''));
  if (!ids.length) return { ytIds: [], sites: [] };
  const u2 = `https://www.wikidata.org/w/api.php?action=wbgetentities&ids=${encodeURIComponent(ids.join('|'))}&props=claims|labels|descriptions&languages=en&format=json&origin=*`;
  const entRes = await fetchText(u2, t => JSON.parse(t));
  const ytIds = [], seenYt = new Set(), sites = [], seenSite = new Set();
  for (const id of ids) {
    const ent = entRes?.entities?.[id]; if (!ent) continue;
    const label = ent.labels?.en?.value || '';
    const desc = ent.descriptions?.en?.value || '';
    for (const c of ent.claims?.P2397 || []) {
      const cid = c?.mainsnak?.datavalue?.value;
      if (/^UC[\w-]{22}$/.test(cid || '') && !seenYt.has(cid)) { seenYt.add(cid); ytIds.push({ cid, label, desc }); }
    }
    for (const c of ent.claims?.P856 || []) {
      const su = safeUrl(c?.mainsnak?.datavalue?.value || '');
      if (su && isPublicWebUrl(su) && !/youtube\.com|twitter\.com|x\.com|facebook\.com|instagram\.com|tiktok\.com|wikipedia\.org/i.test(su)) {
        const h = host(su);
        if (h && !seenSite.has(h)) { seenSite.add(h); sites.push({ url: toHttps(su), label, desc }); }
      }
    }
  }
  return { ytIds: ytIds.slice(0, 4), sites: sites.slice(0, 3) };
}
async function runAddSearch(rawQuery) {
  const q = rawQuery.trim();
  if (!q) {
    ADD.gen++; ADD.query = ''; ADD.results = []; ADD.loading = false; ADD.items.clear();
    renderAddBrowse(); addShow('browse');
    return;
  }
  const gen = ++ADD.gen;
  ADD.query = q;
  ADD.tab = 'all';
  ADD.loading = true;
  ADD.results = [];
  ADD.items.clear();
  addShow('search');

  const seen = new Map(); // normalized feed URL -> index in ADD.results
  const addItem = item => {
    if (gen !== ADD.gen || !item?.feedUrl) return;
    const norm = pairNormFeedUrl(item.feedUrl);
    if (!norm) return;
    if (seen.has(norm)) {
      const ex = ADD.results[seen.get(norm)];
      if (!ex.art && item.art) ex.art = item.art;
      if (!ex.extra && item.extra) ex.extra = item.extra;
      return;
    }
    seen.set(norm, ADD.results.length);
    ADD.results.push(item);
  };

  // 1. Instant local match against curated directory
  const ql = q.toLowerCase();
  const qTerms = ql.split(/\s+/).filter(Boolean);
  for (const f of addCatalog()) {
    const hay = `${f.title} ${f.desc} ${f.topic} ${host(f.siteUrl || f.url)}`.toLowerCase();
    if (qTerms.every(t => hay.includes(t))) {
      addItem({ feedUrl: f.url, title: f.title, subtitle: f.desc || host(f.siteUrl || f.url), siteUrl: f.siteUrl, kind: f.kind, defaultFolder: f.topic, extra: f.topic });
    }
  }
  renderAddResults();

  const cleanQ = q.replace(/^@/, '').trim();
  const tasks = [];

  // 2. Apple Podcasts Search (already in docs/ethos.md)
  tasks.push(pairItunesSearch(cleanQ, 'podcast', 10).then(rows => {
    if (gen !== ADD.gen) return;
    for (const r of rows) {
      const fu = safeUrl(r.feedUrl || ''); if (!fu || !isPublicWebUrl(fu)) continue;
      const eps = r.trackCount ? `${r.trackCount} episodes` : (r.primaryGenreName || '');
      addItem({
        feedUrl: toHttps(fu),
        title: r.collectionName || r.trackName || host(fu),
        subtitle: r.artistName || host(fu),
        art: pairItunesArt(r),
        kind: 'podcast',
        defaultFolder: 'Podcasts',
        extra: eps,
      });
    }
    renderAddResults();
  }).catch(() => {}));

  // 3. Explicit YouTube @handle autodiscovery ONLY when the user entered an @handle (never sends general queries to YouTube)
  const slug = cleanQ.replace(/\s+/g, '');
  if (q.startsWith('@') && cleanQ.length >= 2 && cleanQ.length <= 32 && /^[a-z0-9._-]+$/i.test(slug)) {
    tasks.push((async () => {
      const res = await pairResolveYtChannel('https://www.youtube.com/@' + slug);
      if (gen !== ADD.gen || !res?.feedUrl) return;
      const parsed = await fetchText(res.feedUrl, t => parseFeed(t, res.feedUrl));
      if (gen !== ADD.gen || !parsed) return;
      addItem({
        feedUrl: res.feedUrl,
        title: parsed.title || '@' + slug,
        subtitle: '@' + slug + ' · youtube.com',
        siteUrl: parsed.link || 'https://www.youtube.com/@' + slug,
        kind: 'youtube',
        defaultFolder: 'Videos',
        extra: parsed.items?.length ? `${parsed.items.length} recent videos` : '',
      });
      renderAddResults();
    })().catch(() => {}));
  }

  // 4. Wikidata public API (P2397 YouTube channels + P856 public websites -> direct feed autodiscovery)
  tasks.push((async () => {
    const { ytIds, sites } = await addSearchWikidata(cleanQ);
    if (gen !== ADD.gen) return;
    await Promise.allSettled([
      ...ytIds.map(async ({ cid, label, desc }) => {
        const fu = ytFeedUrl(cid);
        const parsed = await fetchText(fu, t => parseFeed(t, fu));
        if (gen !== ADD.gen || !parsed) return;
        addItem({
          feedUrl: fu,
          title: parsed.title || label || 'YouTube channel',
          subtitle: desc || 'youtube.com',
          siteUrl: parsed.link || 'https://www.youtube.com/channel/' + cid,
          kind: 'youtube',
          defaultFolder: 'Videos',
          extra: parsed.items?.length ? `${parsed.items.length} recent videos` : '',
        });
        renderAddResults();
      }),
      ...sites.map(async ({ url: su, label, desc }) => {
        const found = await fetchOrDiscoverFeed(su, { publicOnly: true });
        if (gen !== ADD.gen || !found?.parsed) return;
        const isPod = found.parsed.items?.some(it => it.audio);
        addItem({
          feedUrl: toHttps(found.url),
          title: found.parsed.title || label || host(su),
          subtitle: desc || host(su),
          siteUrl: found.parsed.link || su,
          art: found.parsed.art || '',
          kind: isPod ? 'podcast' : 'site',
          defaultFolder: isPod ? 'Podcasts' : '',
          extra: host(found.url),
        });
        renderAddResults();
      }),
    ]);
  })().catch(() => {}));

  await Promise.allSettled(tasks);
  if (gen !== ADD.gen) return;
  ADD.loading = false;
  renderAddResults();
}
function addRefreshCardButtons() {
  if (ADD.state === 'search') renderAddResults();
  if (ADD.state === 'browse') renderAddBrowse();
}
async function followAddCard(key) {
  const item = ADD.items.get(key);
  if (!item) return;
  const norm = pairNormFeedUrl(item.feedUrl);
  if (!norm || ADD.pending.has(norm) || alreadySubscribed(item.feedUrl)) return;
  ADD.pending.add(norm);
  addRefreshCardButtons();
  try {
    const folder = $('#add-folder').value.trim() || item.defaultFolder || '';
    const { feed, n } = await discoverAndAdd(item.feedUrl, folder);
    ADD.pending.delete(norm);
    if (S.view.type !== 'feed' && S.mode !== 'all') { S.mode = S.settings.mode = autoModeForFeed(feed); saveSettings(); }
    render();
    renderAddFolders();
    addRefreshCardButtons();
    const isMedia = isYtFeed(feed) || isPodFeed(feed);
    setAddNotice(`Subscribed to ${feed.title} · ${n} item${n === 1 ? '' : 's'}`, isMedia && !feed.pair ? feed.id : '');
  } catch (err) {
    ADD.pending.delete(norm);
    addRefreshCardButtons();
    if (!/already subscribed/i.test(err.message || '')) toast(`Couldn't add ${item.title}: ${err.message}`);
  }
}

function openAdd(prefill = '', { folder = '', search = false } = {}) {
  closeDrawer();
  ADD.gen++;
  ADD.query = ''; ADD.results = []; ADD.loading = false; ADD.tab = 'all'; ADD.items.clear(); ADD.pv = null; ADD.newFolder = false;
  setAddNotice('');
  $('#add-url').value = prefill;
  $('#add-folder').value = folder || (S.view.type === 'folder' ? S.view.name : '');
  renderAddBrowse();
  addShow('browse');
  addSyncActionBtn();
  $('#add-body').scrollTop = 0;
  $('#dlg-add').showModal();
  if (search && prefill.trim()) {
    runAddSearch(prefill.trim());
  } else if (!IN_APP || prefill) {
    $('#add-url').focus();
  }
}

/* ---------- YouTube feed helpers ---------- */
const ytChan = f => YT_CHANNEL_FEED_RE.exec(f?.url || '')?.[1];
const ytFeedUrl = id => 'https://www.youtube.com/feeds/videos.xml?channel_id=' + id;

function pickUrlHint(url) {
  try {
    const u = new URL(url);
    const h = u.hostname.replace(/^www\./, '');
    return u.pathname && u.pathname !== '/' ? h + u.pathname : h;
  } catch { return host(url); }
}
function showPick(pubs, { defaultFolder = '', title = '' } = {}) {
  const subbed = new Set(S.feeds.map(f => f.url));
  parkFold();
  $('#add-pick').innerHTML = `<div class="sect" id="pick-h">${esc(title || `This site has ${pubs.length} feeds`)}</div><div class="sgroup"><div class="pick" role="group" aria-labelledby="pick-h">` + pubs.map(p => {
    const has = subbed.has(p.url) || alreadySubscribed(p.url);
    const hint = pickUrlHint(p.url);
    return `<label${has ? ' class="on"' : ''}><input type="checkbox" value="${esc(p.url)}" data-name="${esc(p.name)}"${has ? ' checked disabled' : p.own ? '' : ' checked'}><span><b>${esc(p.name)}</b><small>${has ? 'Already subscribed' : p.own ? 'Your publication · ' + esc(hint) : esc(hint)}</small></span></label>`;
  }).join('') + '</div></div><p class="scaption">Tick the ones to follow.</p><div data-fold></div><button class="btn primary big" id="add-pick-go" value="go">Subscribe</button>';
  if (defaultFolder && !$('#add-folder').value) $('#add-folder').value = defaultFolder;
  addShow('pick');
  pickCount();
}
function pickCount() {
  const n = $$('#add-pick input:checked:not(:disabled)').length, b = $('#add-pick-go');
  if (b) { b.textContent = n ? `Subscribe to ${n}` : 'Subscribe'; b.disabled = !n; }
}

// Manage feeds: the list (M.q filters it) or, pushed in the same sheet, one feed's page (M.id). Facts about each feed
// come from one pass over the articles, so the list stays quick with hundreds of feeds.
function feedFacts() {
  const m = new Map(), media = feedMedia();
  for (const a of S.articles.values()) {
    let x = m.get(a.feedId); if (!x) m.set(a.feedId, x = { n: 0, unread: 0, art: media.get(a.feedId)?.art || '' });
    x.n++; if (!a.read) x.unread++;
  }
  return m;
}
// the kind is isYtFeed / isPodFeed's (feedMedia): a feed with video files (mediaVideo) used to show as YouTube here only
const factKind = f => isYtFeed(f) ? 'youtube' : isPodFeed(f) ? 'podcast' : 'site';
function feedIcon(f, kind, x) {
  const art = kind === 'podcast' && x?.art ? toHttps(safeUrl(x.art)) : '';
  return `<span class="mf-ic${kind === 'youtube' ? ' yt' : ''}" aria-hidden="true">${art ? `<img class="add-art" data-k="podcast" src="${esc(art)}" alt="" loading="lazy" referrerpolicy="no-referrer">` : favicon(f)}</span>`;
}
function manageRow(f, x) {
  const kind = factKind(f, x), pair = pairedFeed(f), g = creatorGroup(f), n = x?.unread || 0;
  const linked = !!(pair || g.site || (kind === 'site' && (g.pod || g.yt)));
  const state = f.error ? `<span class="bad">${ic('alert')}Couldn't update</span>` : f.lastFetched ? `<span>Updated ${ago(f.lastFetched)}</span>` : '<span>Not checked yet</span>';
  const label = `${f.title}, ${kindName(kind)}, ${n ? n + ' unread' : 'nothing unread'}${pair ? ', paired with ' + pair.title : ''}${f.error ? ", couldn't update" : ''}`;
  return `<button type="button" class="mf-row" data-mfeed="${esc(f.id)}" aria-label="${esc(label)}">${feedIcon(f, kind, x)}<span class="mf-t"><b>${esc(f.title)}</b><small>${kindPill(kind)}${linked ? ic('link') : ''}${state}</small></span><span class="mf-n">${n > 999 ? '999+' : n || ''}</span>${ic('chev')}</button>`;
}
const M = { id: '', q: '', top: 0 };
function renderManage() {
  const facts = feedFacts(), q = M.q.trim().toLowerCase();
  const match = f => !q || `${f.title} ${f.url} ${f.siteUrl || ''} ${f.folder || ''}`.toLowerCase().includes(q);
  const groups = [...groupFeeds()], folders = groups.some(([k]) => k);
  let html = '', shownN = 0;
  for (const [name, fs] of groups) {
    const shown = fs.filter(match); if (!shown.length) continue;
    shownN += shown.length;
    const hid = 'mg-' + hash(name || '-');
    // a folder's header holds its own menu (rename, merge, remove); feeds outside folders get a plain heading
    html += `<div class="m-gh"><h3 class="sect" id="${hid}">${esc(name || (folders ? 'Not in a folder' : 'Feeds'))}<small>${nFeeds(fs.length)}</small></h3>`
      + (name ? `<button type="button" class="m-gmore" data-mfolder="${esc(name)}" aria-label="${esc('Folder options for ' + name)}">${ic('more')}</button>` : '') + `</div>`
      + `<div class="sgroup m-group" role="group" aria-labelledby="${hid}">${shown.map(f => manageRow(f, facts.get(f.id))).join('')}</div>`;
  }
  if (!S.feeds.length) html = `<div class="m-empty">No feeds yet.<br><button type="button" class="btn primary" data-madd>${ic('plus')}Add a feed</button></div>`;
  else if (!shownN) html = `<div class="m-empty">No feeds match “${esc(M.q.trim())}”.</div>`;
  $('#m-groups').innerHTML = html;
  $('#m-sugs').innerHTML = q ? '' : suggestedPairs().slice(0, 3).map(x => `<div class="pair-banner"><span><b>${esc(x.yt.title)}</b> and <b>${esc(x.pod.title)}</b> look like the same show. Pair them, so a video can carry on as audio when you lock your phone?</span><div class="row2"><button type="button" class="btn primary" data-psug="${esc(x.yt.id)}" data-ppod="${esc(x.pod.id)}">Pair</button><button type="button" class="btn" data-pdismiss="${esc(x.key)}">Not now</button></div></div>`).join('');
  // once: where the shortcuts to all this are (long-press, or right-click, in the sidebar)
  if (S.feeds.length && !S.settings.tipFolders) { fTip = true; S.settings.tipFolders = 1; saveSettings(); }
  $('#m-tip-text').textContent = touchy() ? 'Tip: long-press a feed or folder in the feed list for these actions.'
    : 'Tip: right-click a feed or folder in the sidebar for these actions.';
  $('#m-tip').hidden = !fTip || !!q;
  if (M.id) renderFeedDetail();
}
// one feed's page: its name, folder, pairing, updates, addresses, and Unsubscribe
function renderFeedDetail() {
  const f = S.feedMap.get(M.id), d = $('#m-detail');
  if (!f) { closeFeedDetail(); return; }
  if (d.contains(document.activeElement) && document.activeElement.id === 'md-name') return; // mid-edit: leave it
  const x = feedFacts().get(f.id), kind = factKind(f, x), pair = pairedFeed(f);
  const canShow = isShowFeed(f), g = creatorGroup(f);
  const canPair = !f.home;
  const other = isYtFeed(f) ? 'podcast' : 'YouTube channel', site = safeUrl(f.siteUrl || '');
  const pairLabel = canShow ? `Paired ${other}` : 'Paired shows';
  const pairVal = canShow
    ? [pair?.title, g.site?.title].filter(Boolean).join(' · ') || 'None'
    : [g.pod?.title, g.yt?.title].filter(Boolean).join(' · ') || 'None';
  $('#m-title').textContent = f.title;
  d.innerHTML = `<div class="md-head">${feedIcon(f, kind, x)}<h3 tabindex="-1">${esc(f.title)}</h3><span class="add-meta">${kindPill(kind)}<span>${x?.unread || 0} unread · ${x?.n || 0} saved</span></span></div>`
    + `<div class="sgroup">`
    + `<label class="setrow md-name"><span>Name</span><input class="input" id="md-name" value="${esc(f.title)}" autocomplete="off" autocapitalize="words" spellcheck="false" enterkeyhint="done" aria-label="Name"></label>`
    + `<button type="button" class="setrow srow-btn" data-md="folder" aria-label="${esc(`Folder, ${f.folder || 'none'}. Change`)}"><span>Folder</span><span class="md-val">${esc(f.folder || 'None')}${ic('chev')}</span></button>`
    + (canPair ? `<button type="button" class="setrow srow-btn" data-md="pair" aria-label="${esc(`${pairLabel}, ${pairVal}. Change`)}"><span>${pairLabel}</span><span class="md-val">${esc(pairVal)}${ic('chev')}</span></button>` : '')
    // Priority: podcast and YouTube feeds only (or one already prioritized, so it can always be turned off)
    + (isShowFeed(f) || f.priority ? `<div class="setrow"><label for="md-prio">Prioritize</label><input type="checkbox" id="md-prio"${f.priority ? ' checked' : ''}></div>` : '')
    + `</div>`
    + (canPair ? `<p class="scaption">${canShow ? "Pair a YouTube channel with the same show's podcast, and a video carries on as audio when you lock your phone." : 'Link this site with a podcast or YouTube channel to connect matching articles and episodes.'}</p>` : '')
    + (isShowFeed(f) || f.priority ? `<p class="scaption">Unread episodes of a prioritized show lead the list until you've watched or heard them.</p>` : '')
    + `<div class="sect">Updates</div><div class="sgroup">`
    + `<div class="setrow"><span>Last checked</span><span class="md-val">${f.lastFetched ? esc(agoSpoken(f.lastFetched)) : 'Not yet'}</span></div>`
    + (f.error ? `<div class="setrow md-err"><span>Couldn't update</span><span>${esc(f.error)}</span></div>` : '')
    + `<button type="button" class="setrow srow-btn" data-md="refresh"><span>Refresh now</span><span class="ach">${ic('refresh')}</span></button></div>`
    + `<div class="sect">Address</div><div class="sgroup">`
    + (site ? `<button type="button" class="setrow srow-btn" data-md="site" aria-label="${esc('Open website, ' + host(site))}"><span>Open website</span><span class="md-val">${esc(host(site))}${ic('external')}</span></button>` : '')
    + `<button type="button" class="setrow srow-btn" data-md="copy"><span>Copy feed address</span><span class="ach">${ic('copy')}</span></button></div>`
    + `<p class="scaption md-url">${esc(f.url)}</p>`
    + `<div class="sgroup"><button type="button" class="setrow srow-btn md-danger" data-md="unsub">Unsubscribe</button></div>`
    + `<p class="scaption">Starred articles are kept.</p>`;
}
function openFeedDetail(id) {
  if (!S.feedMap.has(id)) return;
  M.top = $('#m-body').scrollTop; M.id = id;
  $('#m-list').hidden = true; $('#m-back').hidden = false; $('#m-add').hidden = true;
  const d = $('#m-detail'); d.hidden = false;
  renderFeedDetail();
  d.classList.remove('m-pushed'); void d.offsetWidth; d.classList.add('m-pushed');
  $('#m-body').scrollTop = 0;
  $('.md-head h3', d)?.focus({ preventScroll: true });
}
function closeFeedDetail() {
  const id = M.id; M.id = '';
  const d = $('#m-detail'); d.hidden = true; d.innerHTML = '';
  $('#m-list').hidden = false; $('#m-back').hidden = true; $('#m-add').hidden = false;
  $('#m-title').textContent = 'Manage feeds';
  renderManage();
  $('#m-body').scrollTop = M.top;
  if (id) $(`#m-groups [data-mfeed="${CSS.escape(id)}"]`)?.focus({ preventScroll: true });
}
// Removing a folder keeps its feeds: they move out of it (Undo puts them back)
function ungroupFolder(name) {
  const ids = new Set(S.feeds.filter(f => (f.folder || '') === name).map(f => f.id));
  if (!name || !ids.size) return;
  const c = S.settings.collapsed, fold = !!c[name], view = S.view.type === 'folder' && S.view.name === name;
  setFolder(ids, name, '');
  delete c[name]; S.collapsedGroups.delete('o:' + name);
  if (view) S.view = { type: 'all' };
  folderChanged();
  haptic('success');
  toast(`Removed folder ${name}`, 'Undo', () => {
    if (!setFolder(ids, '', name)) return;
    if (fold) S.settings.collapsed[name] = true;
    if (view && S.view.type === 'all') S.view = { type: 'folder', name };
    folderChanged();
    announce(`${name} is back`);
  });
}

/* ---------- folders: rename and merge ---------- */
// After a sync: a folder that's gone because all its feeds now share another folder (renamed or merged on another
// device) hands its folded state to that folder (if new here) and, if it's open, the view, keeping the list's place.
function followFolders(before) {
  const c = S.settings.collapsed, now = new Set(S.feeds.map(f => f.folder).filter(Boolean)); let moved = false;
  for (const [old, ids] of before) {
    if (now.has(old)) continue;
    const to = new Set(ids.map(id => S.feedMap.get(id)?.folder).filter(f => f !== undefined));
    if (to.size !== 1) continue;
    const name = [...to][0]; if (!name) continue;
    if (!before.has(name)) { if (c[old]) c[name] = true; else delete c[name]; }
    delete c[old];
    if (S.collapsedGroups.delete('o:' + old) && !before.has(name)) S.collapsedGroups.add('o:' + name);
    if (S.view.type === 'folder' && S.view.name === old) S.view = { type: 'folder', name };
    moved = true;
  }
  if (moved) { saveSettings(); savePlace(); }
}
// Renaming a folder moves every feed in it. A name another folder already has (in any case) merges the two, under
// that folder's spelling. A folder can't be renamed to nothing: feeds leave a folder one at a time, in the Feeds
// manager. Each feed moved is dated, so the rename follows the person to their other devices and wins there.
const folderNames = () => [...groupFeeds().keys()].filter(Boolean);
const topicNames = () => { try { return JSON.parse($('#starter-feeds').textContent).map(t => t.topic).filter(Boolean); } catch { return []; } };
const cleanName = v => String(v || '').replace(/\s+/g, ' ').trim();
const folderLike = (name, except) => folderNames().find(n => n !== except && n.toLowerCase() === name.toLowerCase());
const nFeeds = n => `${n} feed${n === 1 ? '' : 's'}`;
const quoted = n => `‘${n}’`;
function setFolder(ids, from, to) {
  const now = Date.now(); let n = 0;
  for (const f of S.feeds) if (ids.has(f.id) && (f.folder || '') === from) { f.folder = to; f.at = f.fat = now; n++; }
  return n;
}
function folderChanged() {
  saveSettings(); saveFeeds(); syncSoon(); renderNav(); renderList(); savePlace();
  if ($('#dlg-manage').open) renderManage();
}
// returns the folder's new name, or '' if nothing changed
function renameFolder(from, typed) {
  const name = cleanName(typed), into = name && folderLike(name, from), to = into || name;
  const ids = new Set(S.feeds.filter(f => (f.folder || '') === from).map(f => f.id));
  if (!to || to === from || !ids.size) return '';
  const c = S.settings.collapsed;
  const was = { from: !!c[from], to: !!c[to], gFrom: S.collapsedGroups.has('o:' + from), gTo: S.collapsedGroups.has('o:' + to), view: S.view.type === 'folder' && S.view.name === from };
  setFolder(ids, from, to);
  // open or folded as it was (merged: as the folder it joined is); the folder's view and its group follow it
  const fold = into ? was.to : was.from;
  delete c[from]; if (fold) c[to] = true; else delete c[to];
  if (S.collapsedGroups.delete('o:' + from) && !into) S.collapsedGroups.add('o:' + to);
  if (was.view) S.view = { type: 'folder', name: to };
  folderChanged();
  haptic('success');
  toast(into ? `Merged ${from} into ${to}` : `Renamed ${from} to ${to}`, 'Undo', () => {
    if (!setFolder(ids, to, from)) return; // moved elsewhere meanwhile: nothing to undo
    const k = S.settings.collapsed;
    if (was.from) k[from] = true; else delete k[from];
    if (into && was.to) k[to] = true; else delete k[to];
    if (was.gFrom) S.collapsedGroups.add('o:' + from); else S.collapsedGroups.delete('o:' + from);
    if (into && was.gTo) S.collapsedGroups.add('o:' + to); else S.collapsedGroups.delete('o:' + to);
    if (was.view && S.view.type === 'folder' && S.view.name === to) S.view = { type: 'folder', name: from };
    folderChanged();
    announce(`${from} is back`);
  });
  return to;
}

// (once) a tip in Manage feeds about the long-press / right-click on a feed or folder in the sidebar
let fTip = false;
const touchy = () => IN_APP || matchMedia('(pointer:coarse)').matches;

// the menu a long-press (touch) or right-click opens on a folder or feed in the sidebar (the drawer on a phone)
let fmName = '', fmFeedId = '', fmFrom = null;
function positionMenu(d, pt) {
  d.classList.remove('at'); d.style.left = d.style.top = '';
  d.showModal();
  if (pt && !isPhone()) {
    const r = d.getBoundingClientRect();
    d.classList.add('at');
    d.style.left = Math.max(8, Math.min(pt.x, innerWidth - r.width - 8)) + 'px';
    d.style.top = Math.max(8, Math.min(pt.y, innerHeight - r.height - 8)) + 'px';
  }
}
function folderMenu(name, from, pt) {
  if (!folderNames().includes(name)) return;
  const d = $('#dlg-fmenu');
  if (d.open) d.close();
  fmName = name; fmFeedId = ''; fmFrom = from;
  $('#fm-title').textContent = name;
  $('#fm-rename').hidden = false; $('#fm-read').hidden = false; $('#fm-ungroup').hidden = false;
  $('#fm-refresh').hidden = true; $('#fm-priority').hidden = true; $('#fm-move').hidden = true; $('#fm-pair').hidden = true; $('#fm-unsub').hidden = true;
  positionMenu(d, pt);
  $('#fm-rename').focus();
}
function feedMenu(feedId, from, pt) {
  const f = S.feedMap.get(feedId); if (!f || f.home) return;
  const d = $('#dlg-fmenu');
  if (d.open) d.close();
  fmName = ''; fmFeedId = feedId; fmFrom = from;
  $('#fm-title').textContent = f.title;
  $('#fm-rename').hidden = true; $('#fm-read').hidden = true; $('#fm-ungroup').hidden = true;
  $('#fm-refresh').hidden = false; $('#fm-move').hidden = false; $('#fm-unsub').hidden = false;
  const canShow = isShowFeed(f);
  const prb = $('#fm-priority');
  prb.hidden = !canShow && !f.priority;
  if (!prb.hidden) prb.innerHTML = ic('pin', f.priority ? 'fill' : '') + (f.priority ? 'Stop prioritizing' : 'Prioritize');
  const pb = $('#fm-pair');
  pb.hidden = false;
  if (canShow) {
    const target = isYtFeed(f) ? 'podcast' : 'YouTube';
    pb.innerHTML = ic('link') + (f.pair ? `Manage paired ${target}…` : `Pair with ${target}…`);
  } else {
    const g = creatorGroup(f);
    pb.innerHTML = ic('link') + (g.pod || g.yt ? 'Manage paired shows…' : 'Pair with podcast / YouTube…');
  }
  positionMenu(d, pt);
  $('#fm-refresh').focus();
}
function togglePriority(feedId) {
  const f = S.feedMap.get(feedId);
  if (!f || (!isShowFeed(f) && !f.priority)) return;
  const prev = !!f.priority, next = !prev;
  if (next) f.priority = true; else delete f.priority;
  saveFeeds(); renderNav(); renderList();
  if ($('#dlg-manage').open) renderManage();
  haptic(next ? 'medium' : 'light');
  toast(next ? `Prioritized ${f.title}` : `Stopped prioritizing ${f.title}`, 'Undo', () => {
    const curF = S.feedMap.get(feedId); if (!curF) return;
    if (prev) curF.priority = true; else delete curF.priority;
    saveFeeds(); renderNav(); renderList();
    if ($('#dlg-manage').open) renderManage();
  });
}
let mvFeedId = '';
function openMoveFeed(feedId) {
  const f = S.feedMap.get(feedId); if (!f || f.home) return;
  mvFeedId = feedId;
  $('#mv-title').textContent = `Move “${f.title}”`;
  const cur = f.folder || '';
  const names = folderNames();
  $('#mv-chips').innerHTML = `<button type="button" class="add-chip${!cur ? ' on' : ''}" data-mv="">No folder</button>`
    + names.map(n => `<button type="button" class="add-chip${cur === n ? ' on' : ''}" data-mv="${esc(n)}">${esc(n)}</button>`).join('');
  $('#mv-input').value = cur;
  $('#dlg-move').showModal();
  if (!touchy()) $('#mv-input').focus();
}
function applyMoveFeed(feedId, folder) {
  const f = S.feedMap.get(feedId); if (!f || f.home) return;
  const prev = f.folder || '', next = cleanName(folder);
  $('#dlg-move').close();
  if (prev === next) return;
  f.folder = next; saveFeeds(); renderNav(); renderList();
  if ($('#dlg-manage').open) renderManage();
  toast(next ? `Moved ${f.title} to ${next}` : `Removed ${f.title} from ${prev}`, 'Undo', () => {
    const curF = S.feedMap.get(feedId); if (!curF) return;
    curF.folder = prev; saveFeeds(); renderNav(); renderList();
    if ($('#dlg-manage').open) renderManage();
  });
}
let cfResolve = null;
function askConfirm({ title = 'Confirm', body = '', confirmLabel = 'Confirm', cancelLabel = 'Cancel', danger = false } = {}) {
  const d = $('#dlg-confirm');
  if (cfResolve) { const r = cfResolve; cfResolve = null; r(false); }
  if (d.open) d.close();
  $('#cf-title').textContent = title;
  $('#cf-body').textContent = body;
  const ok = $('#cf-ok'), cancel = $('#cf-cancel');
  ok.textContent = confirmLabel;
  cancel.textContent = cancelLabel;
  ok.className = 'btn ' + (danger ? 'danger-fill' : 'primary');
  return new Promise(resolve => {
    cfResolve = resolve;
    const finish = val => {
      if (!cfResolve) return;
      const r = cfResolve; cfResolve = null;
      if (d.open) d.close();
      r(val);
    };
    ok.onclick = () => finish(true);
    cancel.onclick = () => finish(false);
    d.onclose = () => { if (!d.open && cfResolve) { const r = cfResolve; cfResolve = null; r(false); } };
    d.showModal();
    (danger ? cancel : ok).focus();
  });
}
let pressed = 0; // when a long-press opened the menu: the finger lifting isn't also a tap
function folderPress(root) {
  let timer = null, sx = 0, sy = 0;
  const hit = e => e.target.closest?.('.nav-item.folder, .nav-item.feed, .show-tile') || null;
  const openFor = (b, pt) => b.matches('.show-tile') ? feedMenu(b.dataset.feed, b, pt)
    : b.matches('.nav-item.feed') ? feedMenu(b.dataset.id, b, pt)
    : folderMenu(b.dataset.name, b, pt);
  const cancel = () => { clearTimeout(timer); timer = null; };
  root.addEventListener('pointerdown', e => {
    cancel();
    if (e.pointerType === 'mouse') return; // a mouse right-clicks instead
    const b = hit(e); if (!b) return;
    sx = e.clientX; sy = e.clientY;
    timer = setTimeout(() => {
      timer = null; if ($('#dlg-fmenu').open) return;
      pressed = Date.now(); haptic('medium'); openFor(b);
    }, 500);
  });
  root.addEventListener('pointermove', e => { if (timer && Math.hypot(e.clientX - sx, e.clientY - sy) > 10) cancel(); });
  root.addEventListener('pointerup', () => { cancel(); if (pressed) pressed = Date.now(); });
  root.addEventListener('pointercancel', cancel);
  root.addEventListener('scroll', cancel, { passive: true });
  root.addEventListener('contextmenu', e => {
    const b = hit(e); if (!b) return;
    e.preventDefault(); cancel();
    if ($('#dlg-fmenu').open) return; // touch: the long-press opened it already
    const r = b.getBoundingClientRect();
    openFor(b, e.clientX || e.clientY ? { x: e.clientX, y: e.clientY } : { x: r.left + 24, y: r.bottom });
  });
}
// (on the folder under the finger, or on the menu's backdrop, which would close it); a new press starts afresh, so a
// long-press that no click followed can't swallow the next tap
document.addEventListener('pointerdown', () => { pressed = 0; }, true);
document.addEventListener('click', e => { if (pressed && Date.now() - pressed < 400) { e.preventDefault(); e.stopImmediatePropagation(); } pressed = 0; }, true);

// the rename dialog: the name, what will happen (renamed, or merged into a folder of that name), Undo in the toast
let rnFrom = '', rnBack = null;
function openRename(name, back) {
  if (!folderNames().includes(name)) return;
  rnFrom = name; rnBack = back || null;
  const have = new Map();
  for (const n of [...folderNames(), ...topicNames()]) if (n !== name && !have.has(n.toLowerCase())) have.set(n.toLowerCase(), n);
  $('#rn-names').innerHTML = [...have.values()].map(n => `<option value="${esc(n)}"></option>`).join('');
  $('#rn-name').value = name;
  renameNote();
  $('#dlg-rename').showModal();
  const i = $('#rn-name'); i.focus();
  if (touchy()) i.setSelectionRange(i.value.length, i.value.length); else i.select();
}
function renameNote() {
  const name = cleanName($('#rn-name').value), into = name && folderLike(name, rnFrom);
  const n = S.feeds.filter(f => (f.folder || '') === rnFrom).length, note = $('#rn-note'), go = $('#rn-go');
  const inIt = n === 1 ? `The feed in ${quoted(rnFrom)}` : `The ${n} feeds in ${quoted(rnFrom)}`;
  note.classList.toggle('warn', !!into);
  $('#rn-name').removeAttribute('aria-invalid');
  const label = into ? `Merge into ${quoted(into)}` : 'Rename';
  if (go.textContent !== label && $('#dlg-rename').open) announce(into ? `${label}. ${quoted(into)} already exists` : label);
  go.textContent = label;
  if (!name) note.textContent = 'A folder needs a name. To empty it instead, use Remove folder in its menu.';
  else if (name === rnFrom) note.textContent = `${quoted(rnFrom)} has ${nFeeds(n)}.`;
  else if (into) {
    const m = S.feeds.filter(f => f.folder === into).length;
    note.textContent = `${quoted(into)} already has ${nFeeds(m)}. ${inIt} will join ${m === 1 ? 'it' : 'them'}.`;
  } else note.textContent = `${inIt} will move to ${quoted(name)}.`;
}
let rnAt = 0;
function renameSubmit(e) {
  e.preventDefault(); rnAt = Date.now();
  const name = cleanName($('#rn-name').value);
  if (!name) { renameNote(); $('#rn-name').setAttribute('aria-invalid', 'true'); $('#rn-name').focus(); announce($('#rn-note').textContent); return; }
  const back = rnBack, to = name === rnFrom ? '' : renameFolder(rnFrom, name);
  $('#dlg-rename').close();
  // the keyboard / VoiceOver carry on from where the rename started (the folder's row, under its new name)
  let el = back?.isConnected ? back : null;
  if (!el && to && back?.dataset) el = back.dataset.mfolder !== undefined ? $(`#m-groups [data-mfolder="${CSS.escape(to)}"]`)
    : $(`#nav .nav-item.folder[data-name="${CSS.escape(to)}"]`);
  if (el && !el.closest('[inert]')) focusSoon(el);
}

function syncSettingsUI() {
  const s = S.settings;
  $$('dialog [data-set]').forEach(el => {
    const k = el.dataset.set;
    if (el.classList.contains('seg')) {
      const sv = typeof s[k] === 'boolean' ? (s[k] ? '1' : '0') : String(s[k]);
      $$('button', el).forEach(b => { b.classList.toggle('on', b.dataset.v === sv); b.setAttribute('aria-pressed', b.dataset.v === sv); });
    } else if (el.type === 'checkbox') el.checked = !!s[k];
    else el.value = s[k];
  });
  $('#fs-val').textContent = s.fontSize + 'px' + (IN_APP && +document.documentElement.dataset.dt ? ` ${+document.documentElement.dataset.dt > 0 ? '+' : '−'} ${Math.abs(+document.documentElement.dataset.dt)} (iPhone text size)` : '');
  if ($('#aa-fs-val')) $('#aa-fs-val').textContent = s.fontSize + 'px';
  $$('dialog input[type=range][data-set=fontSize]').forEach(r => r.setAttribute('aria-valuetext', s.fontSize + ' points'));
  if ($('#aa-fs-dec')) $('#aa-fs-dec').disabled = s.fontSize <= 15;
  if ($('#aa-fs-inc')) $('#aa-fs-inc').disabled = s.fontSize >= 25;
  $('#s-version').textContent = 'Version ' + $('meta[name=feedme-version]').content + (window.native ? ' · iPhone app' : '');
  if (IN_APP && $('#s-about').hidden) {
    // the app: an About section instead of the version line, and Home Assistant (optional) further down, not first
    $('#s-about').hidden = false; $('#s-version').hidden = true;
    $('#s-about-ver').textContent = $('meta[name=feedme-version]').content;
    $('#s-about').before($('#s-account'));
  }
  if ($('#s-doctor-row')) $('#s-doctor-row').hidden = !nativeHas('doctor');
}
function setSetting(k, v) {
  if (k === 'airpodsNext') v = v === true || v === 1 || v === '1';
  if (k === 'autoplayNext') v = !!v;
  S.settings[k] = v; saveSettings(); applyTheme(); syncSettingsUI();
  if (k === 'filter') S.sticky.clear();
  if (['sort', 'groupBy', 'layout', 'filter'].includes(k)) { if (k !== 'sort') S.collapsedGroups.clear(); renderNav(); renderList(); }
  if (k === 'keepDays') { prune(); render(); }
  if (k === 'menuPos') renderNav(); // the title has room for more, or less
  if (k === 'refreshMins') scheduleAuto();
  if (/^dl|^offline/.test(k)) curate();
  if (k === 'ytPlaysInline' && pairRole(getItem(S.selectedId)).vid) renderReader();
  if (k === 'pocketHandoff' || k === 'autoResumeVideo') { doctorSync(true); updateVideoUI(); }
  if (k === 'autoplayNext') syncNativeAudioQueue();
  if (k === 'airpodsNext') syncRemoteNext();
}

/* ---------- auto refresh ---------- */
let autoTimer;
function scheduleAuto() {
  clearInterval(autoTimer);
  autoTimer = setInterval(() => {
    const m = +S.settings.refreshMins;
    if (m && !document.hidden && Date.now() - S.lastRefresh > m * 60e3) refreshAll(S.feeds, { quiet: true });
  }, 60e3);
}

/* ---------- events ---------- */
function bind() {
  $$('[data-ic]').forEach(el => el.insertAdjacentHTML('afterbegin', ic(el.dataset.ic)));
  // VoiceOver: dialogs are named by their title; a settings row's control (a choice of buttons, a list, a slider) by
  // the row's label
  $$('dialog').forEach((d, i) => { const h = $('.dh h2', d); if (h) { h.id ||= 'dlg-title-' + i; d.setAttribute('aria-labelledby', h.id); } });
  $$('dialog .setrow').forEach((row, i) => {
    const name = row.firstElementChild?.matches('span') && row.firstElementChild;
    const c = $(':scope > .seg, :scope > select, :scope > input[type=range]', row);
    if (!name || !c) return;
    if (c.classList.contains('seg')) c.setAttribute('role', 'group');
    name.id ||= 'setrow-' + i; c.setAttribute('aria-labelledby', name.id);
  });
  // the mini player's thin seek bar: the keyboard's on the web; in the app VoiceOver seeks in the full player instead
  if (IN_APP) { $('#mini-seek').setAttribute('aria-hidden', 'true'); $('#mini-seek').tabIndex = -1; }
  labelControls(document);
  if (nativeHas('announce')) $('#announce').remove();
  new MutationObserver(a11yLayers).observe(document.body, { attributes: true, attributeFilter: ['class'] });
  for (const q of ['(max-width:1180px)', '(max-width:760px)']) matchMedia(q).addEventListener?.('change', a11yLayers);
  a11yLayers();
  // an article in the list opens with Enter or Space too (each is a button for VoiceOver and the keyboard); on the one
  // already open they keep their usual jobs (Space pages the article, Enter opens the original), so a click on a row
  // followed by the keyboard works as it always did
  $('#list').addEventListener('keydown', e => {
    if ((e.key !== 'Enter' && e.key !== ' ') || e.shiftKey || e.metaKey || e.ctrlKey || e.altKey) return;
    const row = e.target.matches('.item > .inner') && e.target.parentElement;
    if (!row || row.dataset.id === S.selectedId) return;
    e.preventDefault(); e.stopPropagation(); e.target.click();
  });

  const openSettings = () => { closeDrawer(); syncSettingsUI(); renderAccount(); $('#dlg-settings').showModal(); if (AC.auth && Date.now() - AC.last > 60e3) sync(); };
  const openManage = () => { closeDrawer(); renderManage(); $('#dlg-manage').showModal(); };

  $('#nav').addEventListener('click', e => {
    if (e.target.closest('#btn-add')) { openAdd(); return; }
    if (e.target.closest('#btn-manage')) { openManage(); return; }
    const t = e.target.closest('[data-toggle]');
    if (t) { e.stopPropagation(); const k = t.dataset.toggle; S.settings.collapsed[k] = !S.settings.collapsed[k]; saveSettings(); renderNav(); return; }
    const b = e.target.closest('[data-view]'); if (b) setView(viewOf(b));
  });

  $('#mode-bar').addEventListener('click', e => {
    const b = e.target.closest('[data-mode]');
    if (!b) return;
    haptic('selection');
    setMode(b.dataset.mode);
  });

  $('#list').addEventListener('click', e => {
    const actEl = e.target.closest('[data-act]');
    const act = actEl?.dataset.act;
    if (act === 'more') { S.listLimit += 200; renderList(); return; }
    if (act === 'add') return openAdd();
    if (act === 'welcome') return welcomeOpen(AC.welcome);
    if (act === 'signin') return haLogin();
    if (act === 'local') return welcomeStarter();
    if (act === 'retry') {
      const f = S.feedMap.get(S.view.id); if (!f) return;
      const b = e.target.closest('button'); b.disabled = true;
      refreshAll([f]).finally(() => { b.disabled = false; }); // offline, or the list didn't redraw: tappable again
      return;
    }
    if (act === 'refreshall') { refreshAll(S.feeds); return; }
    if (act === 'showall') { S.settings.filter = 'all'; saveSettings(); render(); return; }
    if (act === 'showallkinds') { S.showKind = 'all'; buildShows(); return; }
    if (act === 'hubshow') {
      const fid = actEl.dataset.fid || '';
      S.hubShow = fid && S.hubShow === fid ? '' : fid;
      haptic('selection'); renderList({ top: true }); return;
    }
    if (act === 'afilter') { S.audioFilter = actEl.dataset.af || 'all'; haptic('selection'); renderList({ top: true }); return; }
    if (act === 'vfilter') { S.videoFilter = actEl.dataset.vf || 'all'; haptic('selection'); renderList({ top: true }); return; }
    if (act === 'startwalk') { hubStartWalk(); return; }
    if (act === 'watchhero') {
      const aid = actEl.dataset.aid, a = getItem(aid);
      if (a) {
        const cands = hubVideoCandidates(S.view);
        const sessionItems = [a, ...cands.picks.filter(x => x.id !== aid)];
        HUBS.startSession('video', sessionItems);
        const v = pairRole(a).vid || a; YTW.autoplayNext = v.id; selectArticle(aid);
      }
      return;
    }
    if (act === 'openitem') { if (actEl.dataset.aid) selectArticle(actEl.dataset.aid); return; }
    if (act === 'playrow') {
      const aid = actEl.dataset.aid; if (!aid) return;
      const start = !(aid === P.id && playing());
      togglePlay(aid);
      if (start && isPhone()) npShow();
      return;
    }
    if (act === 'qnext') { HUBS.addNext(actEl.dataset.aid, actEl.dataset.kind || ''); return; }
    const tile = e.target.closest('.show-tile'); if (tile) return setView({ type: 'feed', id: tile.dataset.feed });
    const grp = S.groups.get(e.target.closest('[data-g]')?.dataset.g);
    if (grp && act === 'gtoggle') { S.collapsedGroups.has(grp.key) ? S.collapsedGroups.delete(grp.key) : S.collapsedGroups.add(grp.key); renderList(); return; }
    if (grp && act === 'gread') return markRead(grp.items);
    if (act === 'endread') return markAllRead(e.target.closest('button'));
    if (grp && act === 'gopen') return setView(grp.type === 'feed' ? { type: 'feed', id: grp.id } : { type: 'folder', name: grp.name });
    const li = e.target.closest('.item'); if (li) selectArticle(li.dataset.id, { fromList: true });
  });
  $('#list').addEventListener('dblclick', e => { if (e.target.closest('[data-act]')) return; const li = e.target.closest('.item'); if (li) openOriginal(getItem(li.dataset.id)); });

  // broken images: favicons → letter, thumbnails/heroes → hide
  document.addEventListener('error', e => {
    const el = e.target; if (el.tagName !== 'IMG') return;
    // in the app an http picture can't load (e.g. an artwork address saved before toHttps): try it over https once
    if (toHttps(el.src) !== el.src) { el.removeAttribute('srcset'); el.src = toHttps(el.src); return; }
    if (el.classList.contains('fav')) {
      // the app's copy of a site icon is gone: forget it, so it's looked up again next time
      if (el.dataset.fh && iconMap?.[el.dataset.fh]) { delete iconMap[el.dataset.fh]; lsSet('feedme.icons', iconMap); }
      el.outerHTML = `<span class="fav-l" aria-hidden="true">${esc(el.dataset.l || '?')}</span>`;
    }
    else if (el.classList.contains('pair-art')) {
      el.outerHTML = `<span class="pair-art-l${el.classList.contains('yt') ? ' yt' : ''}" aria-hidden="true">${esc(el.dataset.l || '?')}</span>`;
    }
    else if (el.classList.contains('add-art')) {
      const k = el.dataset.k || 'site';
      const sym = k === 'podcast' ? ic('headphones') : k === 'youtube' ? ic('tv') : ic('doc');
      el.outerHTML = `<span class="add-art-l${el.classList.contains('yt') ? ' yt' : ''}" aria-hidden="true">${sym}</span>`;
    }
    else if (el.classList.contains('show-img')) {
      el.outerHTML = `<span class="show-art-l${el.dataset.k === 'video' ? ' yt' : ''}" aria-hidden="true">${esc(el.dataset.l || '?')}</span>`;
    }
    else if (el.classList.contains('hub-av-img')) {
      el.outerHTML = `<span class="hub-av-l" aria-hidden="true">${esc(el.dataset.l || '?')}</span>`;
    }
    else if (el.classList.contains('cimg')) { const it = el.closest('.item'); el.closest('.media')?.remove(); it?.classList.remove('hero'); it?.classList.add('noimg'); }
    else if (el.classList.contains('thumb') || el.closest('figure.hero')) (el.closest('figure.hero') || el).remove();
  }, true);

  // a picture saved for offline reading whose copy is gone: load the original instead
  $('#rpager').addEventListener('error', e => { // #rbody and the pager's panes, whose pages move into it
    const el = e.target;
    if (el.tagName === 'IMG' && el.dataset.src && !el.src.startsWith('http')) el.src = el.dataset.src;
  }, true);
  $('#rbody').addEventListener('click', e => {
    const b = e.target.closest('[data-act]'); if (!b) return;
    if (b.dataset.act === 'full') toggleFull();
    if (b.dataset.act === 'next') selectArticle(b.dataset.id);
    if (b.dataset.act === 'openitem') { if (b.dataset.aid) selectArticle(b.dataset.aid); }
    if (b.dataset.act === 'qnext') HUBS.addNext(b.dataset.aid, b.dataset.kind || '');
    if (b.dataset.act === 'listenart') {
      const aid = b.dataset.aid || S.selectedId;
      const start = !(aid === P.id && playing());
      togglePlay(aid);
      hubUpdateNarrUI();
      if (start && isPhone()) npShow();
    }
    if (b.dataset.act === 'subchan') hubSubscribeChannel(b);
    if (b.dataset.act === 'switchequiv') {
      const aid = b.dataset.aid, slot = b.dataset.slot;
      if (!aid || aid === S.selectedId) return;
      if (slot === 'pod') {
        const cur = getItem(S.selectedId);
        const { vid, f } = cur ? ytCurrent() : { vid: null, f: null };
        if (vid) { ytSavePos(vid, true); ytSend('pause'); ytDoctorStop(); ytYield(false); }
        const target = getItem(aid);
        if (target?.audio) {
          const at = vid && pairRole(vid).pod?.id === target.id ? Math.max(0, Math.floor(ytPos(vid, f) + epOffset(vid.id, vid.feedId))) : (target.pos || 0);
          playEpisode(target.id, { at, autoplay: true });
          if (isPhone()) npShow();
          doctorSync(true);
          return;
        }
      }
      selectArticle(aid);
    }
    if (b.dataset.act === 'dl') dlToggle(b.dataset.aid || S.selectedId);
    if (b.dataset.act === 'pairdl') dlToggle(b.dataset.aid);
    if (b.dataset.act === 'pairlisten') {
      const { a: vid, pod, f } = ytCurrent();
      if (pod) {
        if (vid) { ytSavePos(vid, true); ytSend('pause'); ytDoctorStop(); ytYield(false); }
        const at = vid ? Math.max(0, Math.floor(ytPos(vid, f) + epOffset(vid.id, vid.feedId))) : (pod.pos || 0);
        playEpisode(pod.id, { at, autoplay: true });
        if (isPhone()) npShow();
        doctorSync(true);
      }
    }
    if (b.dataset.act === 'play') { const aid = b.dataset.aid || S.selectedId; const start = !(aid === P.id && playing()); togglePlay(aid); if (start && isPhone()) npShow(); }
    if (b.dataset.act === 'watch') watchVideo(b.dataset.aid || S.selectedId);
    if (b.dataset.act === 'ytplay') ytToggle();
    if (b.dataset.act === 'ytback') ytSkip(-15);
    if (b.dataset.act === 'ytad') ytAdSkip();
    if (b.dataset.act === 'ytundo') ytAdUndo();
    if (b.dataset.act === 'ytnext') ytAdvance();
    if (b.dataset.act === 'vqueue') openQueueDialog('video');
    if (b.dataset.act === 'vsleep') cycleSleep();
    if (b.dataset.act === 'vnextnow') ytPlayNow();
    if (b.dataset.act === 'vnextcancel') ytCancelCountdown();
    if (b.dataset.act === 'ythandoff') { const { a } = ytCurrent(); toggleSessionHandoff(a); }
    if (b.dataset.act === 'ytsync') { YTW.showSyncBar = !YTW.showSyncBar; updateVideoUI(); }
    if (b.dataset.act === 'ytsyncadj') { const { a } = ytCurrent(); if (a) { haptic('light'); setEpOffset(a.id, a.feedId, epOffset(a.id, a.feedId) + (+b.dataset.dt || 0)); } }
    if (b.dataset.act === 'ytsyncreset') { const { a } = ytCurrent(); if (a) { haptic('light'); setEpOffset(a.id, a.feedId, 0); } }
    if (b.dataset.act === 'pairfeed') openPairDialog(b.dataset.fid);
    if (b.dataset.act === 'linkep') openEpLinkDialog(b.dataset.aid);
    if (b.dataset.act === 'ytopen') { e.preventDefault(); ytOpenApp(); }
    if (b.dataset.act === 'ytqueue') ytOpenApp(getItem(S.selectedId), { queue: true });
    if (b.dataset.act === 'hopen') openOriginal();
    if (b.dataset.act === 'haction') homeAction(S.articles.get(S.selectedId), +b.dataset.i);
    if (b.dataset.act === 'send') openSend();
    if (b.dataset.act === 'hfollow') homeFollow(S.articles.get(S.selectedId));
    if (b.dataset.act === 'seek') {
      const cur = getItem(S.selectedId);
      const { vid, pod } = pairRole(cur);
      if (vid && $('#rbody .post > .player iframe[data-ytw]')) ytSeek(+b.dataset.t, true);
      else if (cur?.mediaVideo && !NATIVE) { const v = $('#rbody .player video'); if (v) { v.currentTime = +b.dataset.t; v.play().catch(() => {}); } }
      else playEpisode((pod || cur)?.id, { at: +b.dataset.t });
    }
  });
  const rs = $('#rscroll');
  rs.addEventListener('scroll', () => {
    const max = rs.scrollHeight - rs.clientHeight;
    $('#rprog').style.width = (max > 0 ? Math.min(100, rs.scrollTop / max * 100) : 0) + '%';
    $('#rbar').classList.toggle('scrolled', rs.scrollTop > 4);
    $('#rtop').classList.toggle('show', rs.scrollTop > rs.clientHeight * 1.5);
  }, { passive: true });
  $('#rtop').onclick = () => rs.scrollTo({ top: 0, behavior: smooth() });
  const ul = $('#list');
  ul.addEventListener('scroll', () => {
    $('#ltop').classList.toggle('show', ul.scrollTop > ul.clientHeight * 1.5);
    if (newAbove && ul.scrollTop < 40) showNewPill(0);
    savePlaceSoon();
  }, { passive: true });
  const toTop = () => { showNewPill(0); ul.scrollTo({ top: 0, behavior: smooth() }); };
  $('#ltop').onclick = toTop;
  $('#newpill').onclick = toTop;

  $('#btn-menu').onclick = openDrawer;
  $('#scrim').onclick = closeDrawer;
  $('#btn-refresh').onclick = () => refreshAll();
  $('#btn-markall').onclick = () => markAllRead();
  $('#btn-layout').onclick = () => toggleLayout();
  $('#btn-lmore').onclick = () => {
    const shows = S.view.type === 'shows', uo = S.settings.filter === 'unread';
    $('#lm-view').hidden = shows; $('#lm-filter').hidden = shows;
    $('#lm-filter').innerHTML = ic(uo ? 'list' : 'dot') + (uo ? 'Show read articles too' : 'Show unread only');
    $('#dlg-lmore').showModal();
  };
  $('#shows-bar').addEventListener('click', e => {
    const b = e.target.closest('[data-sk]'); if (!b) return;
    S.showKind = b.dataset.sk; haptic('selection'); buildShows(); $('#list').scrollTop = 0;
  });
  $('#lm-view').onclick = () => { $('#dlg-lmore').close(); openView(); };
  $('#lm-filter').onclick = () => { $('#dlg-lmore').close(); setFilter(S.settings.filter === 'unread' ? 'all' : 'unread'); };
  $('#lm-refresh').onclick = () => { $('#dlg-lmore').close(); refreshAll(); };
  $('#lm-add').onclick = () => { $('#dlg-lmore').close(); openAdd(); };
  $('#lm-manage').onclick = () => { $('#dlg-lmore').close(); openManage(); };
  $('#lm-settings').onclick = () => { $('#dlg-lmore').close(); openSettings(); };
  $('#btn-back').onclick = goBack;
  const openView = () => {
    syncSettingsUI();
    const fo = S.view.type === 'folder' && S.view.name;
    $('#v-folder').hidden = !fo;
    if (fo) { $('#v-fname').textContent = `Folder: ${fo}`; $('#v-rename').setAttribute('aria-label', `Rename folder ${fo}`); }
    $('#dlg-view').showModal();
  };
  $('#btn-view').onclick = openView;
  $('#btn-search').onclick = () => {
    const on = document.body.classList.toggle('searching');
    if (on) $('#search').focus();
    else if ($('#search').value) { $('#search').value = ''; S.query = ''; renderList(); }
  };
  bindTouch();
  $('#btn-prev').onclick = () => move(-1);
  $('#btn-next').onclick = () => move(1);
  $('#btn-read').onclick = () => toggleRead();
  $('#btn-star').onclick = () => toggleStar();
  $('#btn-full').onclick = () => toggleFull();
  $('#btn-aa').onclick = () => { syncSettingsUI(); $('#dlg-aa').showModal(); };
  $('#aa-fs-dec').onclick = () => setSetting('fontSize', Math.max(15, (+S.settings.fontSize || 19) - 1));
  $('#aa-fs-inc').onclick = () => setSetting('fontSize', Math.min(25, (+S.settings.fontSize || 19) + 1));
  $('#btn-share').onclick = () => share();
  $('#btn-open').onclick = () => openOriginal();
  $('#btn-rmore').onclick = () => {
    const a = getItem(S.selectedId); if (!a) return;
    $('#rm-read').innerHTML = ic('dot', a.read ? '' : 'fill') + (a.read ? 'Mark as unread' : 'Mark as read');
    $('#rm-open').disabled = !a.link;
    $('#rm-send').hidden = !!a.virtVideo || !homeOn() || !!(a.home && !a.home.share);
    $('#dlg-rmore').showModal();
  };
  $('#rm-read').onclick = () => { $('#dlg-rmore').close(); toggleRead(); };
  $('#rm-open').onclick = () => { $('#dlg-rmore').close(); openOriginal(); };
  $('#rm-send').onclick = () => { $('#dlg-rmore').close(); openSend(); };
  $('#sd-list').addEventListener('click', e => {
    const b = e.target.closest('[data-uid]'), a = S.articles.get(sendFor); if (!b || !a) return;
    const p = lsGet(HOME_PEOPLE, []).find(x => x.id === b.dataset.uid); if (!p) return;
    $('#dlg-send').close(); sendTo(a, p);
  });
  $('.subbar .seg').addEventListener('click', e => { const b = e.target.closest('[data-filter]'); if (b) setFilter(b.dataset.filter); });
  let st; $('#search').addEventListener('input', e => { clearTimeout(st); st = setTimeout(() => { S.query = e.target.value; S.listLimit = 200; renderList({ top: true }); }, 120); });

  // add
  $('#add-import').onclick = () => { $('#dlg-add').close(); pickOpml(); };
  const addReset = () => {
    ADD.gen++; ADD.query = ''; ADD.results = []; ADD.loading = false; ADD.pv = null;
    renderAddBrowse(); addShow('browse'); addSyncActionBtn();
  };
  $('#add-clear').onclick = () => { $('#add-url').value = ''; addReset(); $('#add-url').focus(); };
  // Paste: iOS shows its Paste bubble; whatever comes in is looked up straight away
  $('#add-paste').onclick = async () => {
    let t = '';
    try { t = (await navigator.clipboard.readText()).trim(); } catch {}
    if (!t) { $('#add-url').focus(); toast('Nothing to paste'); return; }
    $('#add-url').value = t.split(/\s+/).find(w => looksLikeUrl(w)) || t;
    addSyncActionBtn();
    $('#add-form').requestSubmit($('#add-go'));
  };
  $('#add-form').addEventListener('submit', async e => {
    if (e.submitter && e.submitter.value !== 'go') return;
    e.preventDefault();
    const raw = $('#add-url').value.trim();
    const picking = ADD.state === 'pick';
    if (!raw && !picking) { $('#add-url').focus(); return; }
    const btn = picking ? $('#add-pick-go') : $('#add-go'); btn.disabled = true; setAddNotice('');
    const picks = $$('#add-pick input:checked:not(:disabled)');
    // (the keyboard goes, so what's found isn't under it)
    if (matchMedia('(pointer:coarse)').matches) $('#add-url').blur();
    let submitGen = ADD.gen;
    try {
      if (picking) {
        // subscribe to the ticked publications or multi-feed choices
        if (!picks.length) throw new Error('Tick at least one');
        let ok = 0; const fails = [];
        for (const [i, c] of picks.entries()) {
          btn.textContent = `Adding ${i + 1} of ${picks.length}…`;
          try { await discoverAndAdd(c.value, $('#add-folder').value); ok++; c.disabled = true; } catch (err) { fails.push(`${c.dataset.name}: ${err.message}`); }
        }
        render();
        if (submitGen !== ADD.gen || !$('#dlg-add').open) return;
        if (fails.length) { setAddNotice(fails.join(' · ')); pickCount(); }
        else { $('#dlg-add').close(); const fo = $('#add-folder').value.trim(); if (fo) setView({ type: 'folder', name: fo }); }
        if (ok) { haptic('success'); toast(`Subscribed to ${ok} feed${ok === 1 ? '' : 's'}`); }
        return;
      }
      if (!looksLikeUrl(raw)) {
        btn.disabled = false;
        $('#add-url').blur();
        await runAddSearch(raw);
        return;
      }
      // from Siri or the share sheet (go): subscribe now, as asked. Typed or pasted here: show the feed first
      if (intentAdds[0]?.go) {
        btn.textContent = 'Finding…';
        const { feed, n } = await discoverAndAdd(raw, $('#add-folder').value);
        if (submitGen !== ADD.gen || !$('#dlg-add').open) return;
        if (S.view.type !== 'feed' && S.mode !== 'all') { S.mode = S.settings.mode = autoModeForFeed(feed); saveSettings(); }
        $('#dlg-add').close();
        setView({ type: 'feed', id: feed.id });
        toast(`Subscribed to ${feed.title} · ${n} item${n === 1 ? '' : 's'}`);
        return;
      }
      submitGen = ++ADD.gen; ADD.loading = false;
      btn.textContent = 'Finding…';
      addPreviewSkeleton(host(/^https?:\/\//i.test(raw) ? raw : 'https://' + raw) || raw);
      const res = await discoverFeed(raw, { pickMultiple: true });
      if (submitGen !== ADD.gen || !$('#dlg-add').open) return;
      if (res.multiple) showPick(res.multiple);
      else showAddPreview(res);
    } catch (err) {
      if (submitGen !== ADD.gen || !$('#dlg-add').open) return;
      if (picking) setAddNotice(err.message); else showAddError(err, raw);
    } finally { btn.disabled = false; addSyncActionBtn(); }
  });
  $('#add-body').addEventListener('change', e => { if (e.target.closest('#add-pick')) pickCount(); });
  $('#add-fchips').addEventListener('click', e => {
    const b = e.target.closest('[data-afolder],[data-afolder-new]'); if (!b) return;
    if (b.matches('[data-afolder-new]')) { ADD.newFolder = true; $('#add-folder').value = ''; renderAddFolders(); $('#add-folder').focus(); return; }
    ADD.newFolder = false; $('#add-folder').value = b.dataset.afolder;
    renderAddFolders();
    $(`#add-fchips [data-afolder="${CSS.escape(b.dataset.afolder)}"]`)?.focus();
  });
  // a new folder's name: Return keeps it (and doesn't submit the form)
  $('#add-folder').addEventListener('keydown', e => { if (e.key === 'Enter' && !e.isComposing) { e.preventDefault(); e.target.blur(); } });
  $('#add-topics').addEventListener('click', e => {
    const b = e.target.closest('[data-atopic]'); if (!b) return;
    ADD.topic = b.dataset.atopic;
    renderAddBrowse();
  });
  $('#add-tabs').addEventListener('click', e => {
    const b = e.target.closest('[data-atab]'); if (!b) return;
    ADD.tab = b.dataset.atab;
    renderAddResults();
  });
  // the preview of a row in Results or Popular: its feed is fetched and shown as if its address had been pasted
  const addPreviewItem = async key => {
    const item = ADD.items.get(key); if (!item) return;
    const from = ADD.state, gen = ++ADD.gen;
    addPreviewSkeleton(item.title);
    try {
      const found = await discoverFeed(item.feedUrl);
      if (gen === ADD.gen && $('#dlg-add').open) showAddPreview(found, { from, item });
    } catch (err) {
      if (gen !== ADD.gen || !$('#dlg-add').open) return;
      // already followed (or gone): back to the list it came from, with the reason
      addShow(from); setAddNotice(/already/i.test(err.message) ? `You already follow ${item.title}` : `Couldn't load ${item.title}: ${err.message}`);
    }
  };
  $('#dlg-add').addEventListener('click', e => {
    const t = e.target;
    const pb = t.closest('[data-apair]');
    if (pb) { $('#dlg-add').close(); openPairDialog(pb.dataset.apair); return; }
    const fb = t.closest('[data-afollow]');
    if (fb && !fb.disabled) { followAddCard(fb.dataset.afollow); return; }
    const pv = t.closest('[data-aprev]');
    if (pv) { addPreviewItem(pv.dataset.aprev); return; }
    if (t.closest('#add-sub')) { subscribeFromPreview(); return; }
    if (t.closest('[data-aback]')) { ADD.gen++; setAddNotice(''); if (ADD.pv?.from === 'search') { addShow('search'); renderAddResults(); } else addReset(); return; }
    const tr = t.closest('[data-atry]');
    if (tr) { $('#add-url').value = tr.dataset.atry; addSyncActionBtn(); $('#add-form').requestSubmit($('#add-go')); return; }
    const sr = t.closest('[data-asearch]');
    if (sr) { $('#add-url').value = sr.dataset.asearch; addSyncActionBtn(); runAddSearch(sr.dataset.asearch); return; }
    if (t.closest('[data-aretry]')) { $('#add-form').requestSubmit($('#add-go')); return; }
    const op = t.closest('[data-aopen]');
    if (op) { $('#dlg-add').close(); setView({ type: 'feed', id: op.dataset.aopen }); }
  });
  $('#dlg-add').addEventListener('close', () => { ADD.gen++; });
  $('#add-url').addEventListener('input', () => {
    if (ADD.state === 'pick' || ADD.state === 'error' || ADD.state === 'preview') { ADD.gen++; addShow('browse'); }
    addSyncActionBtn();
    if (!$('#add-url').value.trim()) addReset();
  });

  // manage
  $('#m-q').addEventListener('input', e => { M.q = e.target.value; renderManage(); });
  $('#m-back').onclick = closeFeedDetail;
  $('#m-add').onclick = () => { $('#dlg-manage').close(); openAdd(); };
  $('#m-list').addEventListener('click', e => {
    const t = e.target;
    const p = t.closest('[data-psug]');
    if (p) { pairFeeds(p.dataset.psug, p.dataset.ppod); renderManage(); return; }
    const d = t.closest('[data-pdismiss]');
    if (d) { dismissPairSuggestion(d.dataset.pdismiss); renderManage(); return; }
    const r = t.closest('[data-mfeed]');
    if (r) { openFeedDetail(r.dataset.mfeed); return; }
    const fo = t.closest('[data-mfolder]');
    if (fo) { folderMenu(fo.dataset.mfolder, fo); return; }
    if (t.closest('[data-madd]')) { $('#dlg-manage').close(); openAdd(); }
  });
  // the feed's name saves when the field is left, or on Return (which also puts the keyboard away)
  $('#m-detail').addEventListener('change', e => {
    const f = S.feedMap.get(M.id); if (!f) return;
    // the detail re-renders under the switch: keep the focus on it (keyboard, VoiceOver)
    if (e.target.id === 'md-prio') { if (!!f.priority !== e.target.checked) togglePriority(f.id); $('#md-prio')?.focus({ preventScroll: true }); return; }
    if (e.target.id !== 'md-name') return;
    const v = cleanName(e.target.value) || host(f.url);
    e.target.value = v;
    if (f.title === v) return;
    f.title = v; saveFeeds(); renderNav(); renderList();
    $('#m-title').textContent = v; $('#m-detail .md-head h3').textContent = v;
    announce(`Renamed to ${v}`);
  });
  $('#m-detail').addEventListener('keydown', e => {
    if (e.key === 'Enter' && !e.isComposing && e.keyCode !== 229 && e.target.id === 'md-name') { e.preventDefault(); e.target.blur(); }
  });
  $('#m-detail').addEventListener('click', async e => {
    const b = e.target.closest('[data-md]'), f = S.feedMap.get(M.id); if (!b || !f) return;
    const act = b.dataset.md;
    if (act === 'folder') openMoveFeed(f.id);
    else if (act === 'pair') openPairDialog(f.id);
    else if (act === 'site') { const u = safeUrl(f.siteUrl || ''); if (u) window.open(u, '_blank', 'noopener'); }
    else if (act === 'copy') { try { await navigator.clipboard.writeText(f.url); toast('Feed address copied'); } catch { toast(f.url); } }
    else if (act === 'unsub') {
      const ok = await askConfirm({ title: `Unsubscribe from ${f.title}?`, body: 'Its articles go too, except the ones you starred.', confirmLabel: 'Unsubscribe', danger: true });
      if (ok && S.feedMap.has(f.id)) { removeFeedWithUndo(f.id); closeFeedDetail(); }
    } else if (act === 'refresh') {
      b.classList.add('spin'); b.disabled = true;
      try { const n = await refreshFeed(f); toast(`${f.title}: ${n} new`); } catch (err) { f.error = err.message; toast(`${f.title}: ${err.message}`); }
      saveFeeds(); flush(); render();
      if ($('#dlg-manage').open) renderManage();
    }
  });
  $('#pair-form').addEventListener('submit', e => {
    e.preventDefault();
    if (PAIR.busy) return;
    const m = PAIR.modal; if (!m || m.mode !== 'feed') return;
    const f = S.feedMap.get(m.feedId); if (!f) return;
    const q = $('#pair-q').value.trim();
    if (matchMedia('(pointer:coarse)').matches) $('#pair-q').blur();
    runPairDiscovery(f, { query: q, fresh: !q });
  });
  $('#pair-retry').onclick = () => {
    if (PAIR.busy) return;
    const m = PAIR.modal; if (!m || m.mode !== 'feed') return;
    const f = S.feedMap.get(m.feedId); if (!f) return;
    $('#pair-q').value = '';
    runPairDiscovery(f, { fresh: $('#pair-retry').textContent === 'Search again' });
  };
  $('#pair-found').addEventListener('click', async e => {
    const b = e.target.closest('[data-pcand]');
    if (!b || b.disabled || PAIR.busy || !PAIR.modal || PAIR.modal.mode !== 'feed') return;
    const cand = PAIR.cands.get(b.dataset.pcand); if (!cand) return;
    const fid = PAIR.modal.feedId;
    const existing = pairExistingFeedFor(cand.kind, cand.feedUrl, cand.channelId);
    const run = ++PAIR.run;
    const prevHtml = b.innerHTML;
    setPairBusy(true);
    b.textContent = existing ? 'Pairing…' : 'Subscribing…';
    try {
      const ok = await subscribeAndPair(fid, cand, run);
      if (run === PAIR.run && $('#dlg-pair').open) {
        setPairBusy(false);
        if (ok) {
          $('#dlg-pair').close();
          if ($('#dlg-manage').open) renderManage();
        }
      }
    } catch (err) {
      if (run === PAIR.run) {
        setPairBusy(false);
        b.innerHTML = prevHtml;
      }
      toast(`Couldn't pair: ${err.message || 'feed unavailable'}`);
    }
  });
  $('#dlg-pair').addEventListener('close', () => { PAIR.run++; PAIR.busy = false; });
  $('#pair-list').addEventListener('click', e => {
    const b = e.target.closest('[data-pick]'); if (!b || b.disabled || PAIR.busy || !PAIR.modal) return;
    const m = PAIR.modal;
    $('#dlg-pair').close();
    if (m.mode === 'feed') { pairFeeds(m.feedId, b.dataset.pick); if ($('#dlg-manage').open) renderManage(); }
    else if (m.mode === 'site') { pairSiteFeed(b.dataset.pick, m.feedId); if ($('#dlg-manage').open) renderManage(); }
    else if (m.mode === 'ep') {
      if (m.isVid) setManualEpPair(m.articleId, b.dataset.pick);
      else setManualEpPair(b.dataset.pick, m.articleId);
      toast('Episode linked');
    }
  });
  $('#pair-clear').onclick = () => {
    const m = PAIR.modal; if (!m) return;
    $('#dlg-pair').close();
    if (m.mode === 'feed') { unpairFeed(m.feedId); if ($('#dlg-manage').open) renderManage(); }
    else if (m.mode === 'site') { unpairSiteFeed(m.feedId); if ($('#dlg-manage').open) renderManage(); }
    else if (m.mode === 'ep') {
      const a = S.articles.get(m.articleId), partner = pairedArticle(a);
      const vidId = m.isVid ? m.articleId : partner?.id;
      if (vidId) setManualEpPair(vidId, '');
      toast('Episode unlinked');
    }
  };
  $('#pair-add').onclick = () => { $('#dlg-pair').close(); openAdd(); };
  $('#dlg-queue')?.addEventListener('click', e => {
    const b = e.target.closest('[data-qact]'); if (!b) return;
    const act = b.dataset.qact, id = b.dataset.aid || '', kind = HUBS.queueKind;
    if (act === 'sleep') { cycleSleep(); return; }
    if (act === 'reset') { HUBS.resetQueueToTimely(kind); return; }
    if (act === 'clear') { HUBS.clearQueue(kind); return; }
    if (!id) return;
    if (act === 'up') HUBS.moveInQueue(id, -1, kind);
    else if (act === 'down') HUBS.moveInQueue(id, 1, kind);
    else if (act === 'remove') { HUBS.removeFromQueue(id, kind); toast('Removed from Up Next'); }
    else if (act === 'play') {
      const it = getItem(id); if (!it) return;
      $('#dlg-queue').close();
      if (kind === 'video') {
        const v = pairRole(it).vid || it;
        YTW.autoplayNext = v.id;
        selectArticle(it.id);
      } else {
        playEpisode(it.id, { autoplay: true });
        if (isPhone()) npShow();
      }
    }
  });
  $('#q-autoplay')?.addEventListener('change', e => setSetting('autoplayNext', e.target.checked));
  $('#s-doctor').onclick = () => openDoctorDialog();
  $('#doc-refresh').onclick = () => refreshDoctorDialog();
  $('#doc-clear').onclick = async () => {
    if (!nativeHas('doctor')) return;
    await native.call('doctor.clear').catch(() => {});
    refreshDoctorDialog();
  };
  $('#doc-copy').onclick = async () => {
    await refreshDoctorDialog();
    if (!lastDoctorSnap) return;
    const c = lastDoctorSnap.checkpoint || {};
    const head = `FeedMe Stream Doctor | engine=${c.engine} intent=${c.intent} net=${c.net} route=${c.route} handoff=${c.handoffActive ? 'active' : c.handoffEnabled ? 'armed' : 'off'} recoveries=${c.recoveries || 0}`;
    const lines = [head, ...(lastDoctorSnap.events || []).map(e => `${e.time} [${e.tag}] ${e.detail}`)];
    try { await navigator.clipboard.writeText(lines.join('\n')); toast('Flight log copied'); }
    catch { toast('Could not copy log'); }
  };
  $('#m-tip-x').onclick = () => { fTip = false; $('#m-tip').hidden = true; $('#m-groups button')?.focus(); };
  // closing leaves the list as it opens next time: no filter, no feed pushed
  $('#dlg-manage').addEventListener('close', () => { fTip = false; M.q = ''; $('#m-q').value = ''; if (M.id) { M.id = ''; $('#m-detail').hidden = true; $('#m-list').hidden = false; $('#m-back').hidden = true; $('#m-add').hidden = false; $('#m-title').textContent = 'Manage feeds'; } });
  folderPress($('#nav'));
  folderPress($('#list'));
  $('#fm-rename').onclick = () => { $('#dlg-fmenu').close(); openRename(fmName, fmFrom); };
  $('#fm-ungroup').onclick = () => { $('#dlg-fmenu').close(); ungroupFolder(fmName); };
  $('#fm-read').onclick = () => { $('#dlg-fmenu').close(); markRead([...S.articles.values()].filter(a => inView(a, { type: 'folder', name: fmName }))); };
  $('#fm-refresh').onclick = () => { $('#dlg-fmenu').close(); const f = S.feedMap.get(fmFeedId); if (f) refreshAll([f]); };
  $('#fm-priority').onclick = () => { $('#dlg-fmenu').close(); togglePriority(fmFeedId); };
  $('#fm-move').onclick = () => { $('#dlg-fmenu').close(); openMoveFeed(fmFeedId); };
  $('#fm-pair').onclick = () => { $('#dlg-fmenu').close(); closeDrawer(); openPairDialog(fmFeedId); };
  $('#fm-unsub').onclick = () => { $('#dlg-fmenu').close(); removeFeedWithUndo(fmFeedId); };
  $('#mv-chips').addEventListener('click', e => { const b = e.target.closest('[data-mv]'); if (b) applyMoveFeed(mvFeedId, b.dataset.mv); });
  $('#mv-form').addEventListener('submit', e => { if (e.submitter && e.submitter.value !== 'go') return; e.preventDefault(); applyMoveFeed(mvFeedId, $('#mv-input').value); });
  $('#v-rename').onclick = () => { const v = S.view; $('#dlg-view').close(); if (v.type === 'folder') openRename(v.name, isPhone() ? $('#btn-lmore') : $('#btn-view')); };
  $('#rn-name').addEventListener('input', renameNote);
  // Return renames. WebKit keeps the Return that closes the field's suggestions from submitting: if it didn't pick one
  // (the name is unchanged) and nothing was submitted, submit now
  $('#rn-name').addEventListener('keydown', e => {
    if (e.key !== 'Enter' || e.isComposing || e.keyCode === 229) return;
    const v = e.target.value, t = Date.now();
    setTimeout(() => { if ($('#dlg-rename').open && $('#rn-name').value === v && rnAt < t) $('#rn-form').requestSubmit($('#rn-go')); }, 60);
  });
  $('#rn-form').addEventListener('submit', renameSubmit);
  $('#m-import').onclick = pickOpml;
  $('#m-export').onclick = exportOPML;

  // settings
  $('#btn-settings').onclick = openSettings;
  $('#s-manage-feeds').onclick = () => { $('#dlg-settings').close(); openManage(); };
  $('#s-account').addEventListener('click', e => { const b = e.target.closest('[data-acct]'); if (b) accountAction(b.dataset.acct); });
  $('#s-account').addEventListener('change', e => { if (e.target.id === 's-sync-warn') accountAction('syncwarn'); });
  $('#w-list').addEventListener('change', e => {
    if (e.target.classList.contains('wfold')) $$('input[data-u]', e.target.closest('.wgrp')).forEach(i => i.checked = e.target.checked);
    welcomeCount();
  });
  $('#w-list').addEventListener('click', e => {
    const b = e.target.closest('.wmore'); if (!b) return;
    const p = $('.pick', b.closest('.wgrp')); p.hidden = !p.hidden; b.setAttribute('aria-expanded', !p.hidden);
  });
  $('#w-all').onclick = () => { $$('#w-list input[type=checkbox]').forEach(i => i.checked = true); welcomeCount(); };
  $('#w-none').onclick = () => { $$('#w-list input[type=checkbox]').forEach(i => i.checked = false); welcomeCount(); };
  $('#w-go').onclick = welcomeDone;
  $('#w-add').onclick = () => { $('#dlg-welcome').close(); openAdd(); };
  $('#dlg-welcome').addEventListener('close', () => { if (S.feeds.length && AC.welcome?.topics) AC.welcome = null; renderList(); });
  $$('#settings-body, #view-body, #aa-body').forEach(d => d.addEventListener('click', e => {
    const b = e.target.closest('.seg[data-set] button'); if (!b) return;
    setSetting(b.parentElement.dataset.set, b.dataset.v);
  }));
  matchMedia('(max-width:760px)').addEventListener?.('change', () => renderList());
  $$('#settings-body input[data-set], #settings-body select[data-set], #aa-body input[data-set]').forEach(el => el.addEventListener('input', () => {
    const k = el.dataset.set;
    setSetting(k, el.type === 'checkbox' ? el.checked : el.type === 'range' || el.tagName === 'SELECT' ? +el.value : el.value);
  }));
  $('#s-clear').onclick = async () => {
    if (!await askConfirm({
      title: 'Clear cached articles?',
      body: 'Starred articles are kept. Everything else will be re-fetched on next refresh as unread.',
      confirmLabel: 'Clear cache',
      danger: true,
    })) return;
    ytClearActive(false);
    const dels = [...S.articles.values()].filter(a => !a.starred).map(a => a.id);
    dels.forEach(id => S.articles.delete(id)); if (dels.length) invalidateDups(); DB.write([], dels);
    S.feeds.forEach(f => delete f.lastFetched); saveFeeds(); S.selectedId = null; render(); toast('Cleared');
  };
  $('#s-reset').onclick = async () => {
    if (!await askConfirm({
      title: 'Reset everything?',
      body: AC.auth
        ? 'This deletes all subscriptions, articles, and settings on this device. Your Home Assistant profile keeps your subscriptions and stars, and they come back here.'
        : 'This deletes all subscriptions, articles, and settings on this device.',
      confirmLabel: 'Reset everything',
      danger: true,
    })) return;
    if (NATIVE) await native.call('audio.unload').catch(() => {});
    if (nativeHas('doctor')) await native.call('doctor.reset').catch(() => {});
    ['feedme.feeds', 'feedme.settings', 'feedme.gone', 'feedme.stars', 'feedme.acct', 'feedme.local', 'feedme.icons', 'feedme.picked', 'feedme.schema', 'feedme.queue', 'feedme.upnext'].forEach(k => localStorage.removeItem(k)); DB.clear(); location.reload();
  };

  $$('dialog [data-close]').forEach(b => b.onclick = () => b.closest('dialog').close());
  $$('dialog').forEach(d => {
    let downOut = false;
    const outside = e => {
      const r = d.getBoundingClientRect();
      return e.clientX < r.left || e.clientX > r.right || e.clientY < r.top || e.clientY > r.bottom;
    };
    // Close on `click`, not `pointerup`: closing earlier would let WebKit's synthesized click from the same tap land
    // on whatever the sheet uncovered. Requiring the press to start outside too keeps a drag out of a field from closing it.
    d.addEventListener('pointerdown', e => { downOut = e.target === d && outside(e); });
    d.addEventListener('pointercancel', () => { downOut = false; });
    d.addEventListener('click', e => { if (downOut && e.target === d && outside(e)) d.close(); downOut = false; });
  });

  // OPML / YouTube CSV file input
  $('#file-opml').addEventListener('change', async e => { const f = e.target.files[0]; if (f) handleOpmlText(await f.text()); });

  addEventListener('online', () => {
    renderList();
    const cur = getItem(S.selectedId), { vid, pod } = pairRole(cur);
    if (vid && pod && !playing() && $('#rbody .episode')) renderReader();
    refreshAll(S.feeds, { quiet: true });
  });
  addEventListener('offline', () => renderList());
  addEventListener('feedme-textsize', () => { if (S.ready) renderList(); }); // the iPhone's text size changed
  addEventListener('keydown', onKey);
}

// a <label> around or for a control names it (aria-label) and is itself hidden from VoiceOver, so the control is one
// stop with the whole label as its name; tapping the label still works
function labelControls(root) {
  for (const l of $$('label', root)) {
    const c = l.htmlFor ? document.getElementById(l.htmlFor) : $('input,select,textarea', l);
    if (!c || c.hasAttribute('aria-label')) continue;
    const parts = [], w = document.createTreeWalker(l, NodeFilter.SHOW_TEXT);
    while (w.nextNode()) { const v = w.currentNode.nodeValue.replace(/\s+/g, ' ').trim(); if (v && !c.contains(w.currentNode)) parts.push(v); }
    const t = parts.join(', ');
    if (!t) continue;
    c.setAttribute('aria-label', t);
    if (l.contains(c)) { for (const n of l.children) if (n !== c) n.setAttribute('aria-hidden', 'true'); }
    else l.setAttribute('aria-hidden', 'true');
  }
}

/* ---------- touch: swipe cards, pull to refresh, edge-swipe back ---------- */
function bindTouch() {
  const list = $('#list'), ptr = $('#ptr'), SWIPE = 80, PULL = 70;
  ptr.innerHTML = ic('refresh');
  let sw = null, pull = null, suppressClick = 0;
  list.addEventListener('touchstart', e => {
    if (e.touches.length > 1) {
      if (sw?.on) { sw.it.classList.remove('swiping'); sw.it.querySelector('.inner').style.transform = ''; sw.bg?.remove(); }
      if (pull) resetPtr();
      sw = pull = null; return;
    }
    const t = e.touches[0], it = e.target.closest('.item');
    sw = it && !e.target.closest('[data-act]') ? { it, x: t.clientX, y: t.clientY, dx: 0, on: false } : null;
    pull = list.scrollTop <= 0 && !S.refreshing && !e.target.closest('[data-hub]') ? { x: t.clientX, y: t.clientY, d: 0 } : null;
  }, { passive: true });
  list.addEventListener('touchmove', e => {
    const t = e.touches[0];
    if (sw) {
      const dx = t.clientX - sw.x, dy = t.clientY - sw.y;
      if (!sw.on) {
        if (Math.abs(dy) > 10 && Math.abs(dy) > Math.abs(dx)) sw = null;
        else if (Math.abs(dx) > 12) {
          const a = getItem(sw.it.dataset.id);
          sw.on = true; pull = null; sw.it.classList.add('swiping');
          sw.it.insertAdjacentHTML('afterbegin', `<div class="swbg" aria-hidden="true"><span class="l">${ic('check')}${a?.read ? 'Unread' : 'Read'}</span><span class="r">${a?.starred ? 'Unstar' : 'Star'}${ic('star', 'fill')}</span></div>`);
          sw.bg = sw.it.firstElementChild;
        }
      }
      if (sw?.on) {
        e.preventDefault();
        sw.dx = dx;
        const lim = sw.it.offsetWidth * 0.55, d = Math.max(-lim, Math.min(lim, dx));
        sw.it.querySelector('.inner').style.transform = `translateX(${d}px)`;
        sw.bg.className = 'swbg ' + (dx > 0 ? 'r' : 'l') + (Math.abs(dx) > SWIPE ? ' armed' : '');
        // a tick each time the swipe crosses the point where letting go marks read / stars
        const armed = Math.abs(dx) > SWIPE; if (armed !== !!sw.armed) { sw.armed = armed; if (armed) haptic('selection'); }
        return;
      }
    }
    if (pull) {
      const d = t.clientY - pull.y;
      if (d <= 0 || list.scrollTop > 0 || Math.abs(t.clientX - pull.x) > d) { resetPtr(); pull = null; return; }
      pull.d = d;
      ptr.classList.add('pulling'); ptr.classList.toggle('armed', d > PULL);
      if (d > PULL && !pull.armed) haptic('medium'); // far enough: letting go refreshes
      pull.armed = d > PULL;
      ptr.style.top = list.offsetTop + 'px';
      ptr.style.opacity = Math.min(1, d / PULL);
      ptr.style.transform = `translateY(${Math.min(d * 0.5, 64) - 20}px) rotate(${d * 3}deg)`;
    }
  }, { passive: false });
  const resetPtr = () => { ptr.classList.remove('pulling', 'armed'); ptr.style.opacity = 0; ptr.style.transform = ''; };
  const end = () => {
    if (pull) { if (pull.d > PULL) refreshAll(); resetPtr(); pull = null; }
    if (!sw) return;
    const st = sw; sw = null;
    if (!st.on) return;
    suppressClick = Date.now();
    st.it.classList.remove('swiping');
    st.it.querySelector('.inner').style.transform = '';
    setTimeout(() => {
      st.bg.remove();
      const a = getItem(st.it.dataset.id);
      if (a && Math.abs(st.dx) > SWIPE) st.dx > 0 ? toggleRead(a) : (!a.virtVideo && toggleStar(a));
    }, 200);
  };
  list.addEventListener('touchend', end); list.addEventListener('touchcancel', end);
  // pinch the list: fingers apart for cards, together for the compact list (one switch per pinch). One finger scrolls
  // as ever; two never scroll here anyway.
  let pinch = null;
  const span = ts => Math.hypot(ts[0].clientX - ts[1].clientX, ts[0].clientY - ts[1].clientY);
  list.addEventListener('touchstart', e => { pinch = e.touches.length === 2 ? { d: span(e.touches), done: false } : null; }, { passive: true });
  list.addEventListener('touchmove', e => {
    if (!pinch || e.touches.length !== 2 || S.view.type === 'shows') return;
    e.preventDefault();
    const r = span(e.touches) / pinch.d;
    if (!pinch.done && (r > 1.3 || r < .77)) { pinch.done = true; toggleLayout(r > 1 ? 'cards' : 'compact'); }
  }, { passive: false });
  const pinchEnd = e => { if (e.touches.length < 2) pinch = null; };
  list.addEventListener('touchend', pinchEnd); list.addEventListener('touchcancel', pinchEnd);
  list.addEventListener('click', e => { if (Date.now() - suppressClick < 450) { e.stopImmediatePropagation(); e.preventDefault(); } }, true);

  // swipe in from the left edge of the reader to go back (iOS home-screen apps have no back gesture)
  const rd = $('#reader'); let es = null;
  rd.addEventListener('touchstart', e => {
    const t = e.touches[0];
    es = isPhone() && document.body.classList.contains('reading') && t.clientX < 30 ? { x: t.clientX, y: t.clientY, dx: 0, on: false } : null;
  }, { passive: true });
  rd.addEventListener('touchmove', e => {
    if (!es) return;
    const t = e.touches[0], dx = t.clientX - es.x, dy = t.clientY - es.y;
    if (!es.on) { if (Math.abs(dy) > Math.abs(dx)) { es = null; return; } if (dx < 8) return; es.on = true; rd.style.transition = 'none'; }
    e.preventDefault();
    es.dx = Math.max(0, dx); rd.style.transform = `translateX(${es.dx}px)`;
  }, { passive: false });
  const rend = () => {
    if (!es) return;
    const st = es; es = null;
    rd.style.transition = '';
    if (st.on && st.dx > 90) goBack();
    rd.style.transform = '';
  };
  rd.addEventListener('touchend', rend); rd.addEventListener('touchcancel', rend);
  bindPager(); // swipe sideways for the next / previous article
}

function onKey(e) {
  if ($('dialog[open]') || e.key !== 'Escape') return;
  if (NP.open) return npHide();
  if (typing()) { document.activeElement.blur(); return; }
  if (document.body.classList.contains('drawer-open')) return closeDrawer();
  if (document.body.classList.contains('reading')) return goBack();
}

/* ---------- your account (Home Assistant) ---------- */
// Optional sync with the user's own Home Assistant server: keeps subscriptions and starred articles in their HA
// profile (frontend user data: key feed_me, and starred articles' full text in feed_me.s.*). Read state, settings and
// the article cache stay on this device.
// Merging: every feed and star carries the time it last changed, removed feeds and unstars leave a dated tombstone,
// and the newest change wins, so two devices never undo each other. Each write reads the profile first.
const AC = { auth: null, user: null, starter: null, sig: null, applying: false, busy: null, again: false, last: 0, tried: 0, err: '', welcome: null, newer: 0, size: 0, stored: 0, stars: 0, wrote: 0 };
const SYNC_KEY = 'feed_me';
const haBase = () => window.native?.ha || location.origin;
const haHosted = () => !!window.native?.ha;
const lsGet = (k, d) => { try { return JSON.parse(localStorage.getItem(k) || 'null') ?? d; } catch { return d; } };
const authErr = msg => Object.assign(new Error(msg), { auth: true });
// In the iOS app (caps 'auth') the app holds the session: it signs in with a system sheet, keeps the refresh token in
// the Keychain and hands this page a current access token for the sync WebSocket (strictly subscriptions and stars).
// "Don't sync on this phone" is feedme.local ("Use on this device only").
const NAUTH = window.native?.caps?.includes('auth') ? window.native : null;
const nCall = (m, a) => native.call(m, a, { timeout: m === 'auth.signIn' || m === 'ha.set' ? 0 : NATIVE_TIMEOUT }).catch(e => { const t = String(e?.message || e); throw t.startsWith('AUTH: ') ? authErr(t.slice(6)) : new Error(t); });
const noSync = () => !!NAUTH && !!localStorage.getItem('feedme.local');

function haSave(d) {
  AC.auth = d; homeUser = null; buildFeedMap();
  if (S.view?.type === 'feed' && !S.feedMap.has(S.view.id)) S.view = { type: 'all' }; // Home, after signing out
}
async function haLogin() {
  if (!NAUTH) return;
  flush(); savePlace(); localStorage.removeItem('feedme.signedout');
  return haNativeSignIn();
}
async function haToken(force) {
  if (!AC.auth || !NAUTH) throw authErr('Not signed in');
  // Signed out while a token request was out: its answer must not sign this page back in.
  const gone = () => { if (!AC.auth) throw new Error('Signed out'); };
  const t = await nCall('auth.token', { force: !!force });
  gone();
  AC.auth = { ...AC.auth, access_token: t.access_token, expires: t.expires };
  return t.access_token;
}
// The app: the session it already holds, else an earlier sign-in (feedme.ha, copied over with the rest
// of this storage), handed to the app once and removed from here. Refreshes keep using the client_id it was issued to.
async function haNativeLoad() {
  const old = lsGet('feedme.ha', null);
  try {
    let st = await nCall('auth.state');
    if (st.signedIn) localStorage.removeItem('feedme.ha'); // the app's own sign-in wins
    if (!st.signedIn && old?.refresh_token) {
      let clientId = old.clientId; try { clientId ||= new URL(old.hassUrl || 'https://homeassistant.local').origin + '/'; } catch {}
      let ha = haBase(); try { ha = old.hassUrl || new URL(clientId).origin; } catch {}
      const r = await nCall('auth.adopt', { refresh_token: old.refresh_token, access_token: old.access_token || '', expires: old.expires || 0,
        clientId, ha, revoke: old.from === 'feedme' }).catch(() => ({}));
      if (r.adopted) {
        localStorage.removeItem('feedme.ha'); localStorage.removeItem('feedme.local');
      }
      if (r.reload) return new Promise(() => {}); // the app reloads this page with Home Assistant's address
      st = await nCall('auth.state');
    }
    AC.auth = st.signedIn ? { native: 1 } : null;
  } catch { AC.auth = null; }
}
async function haNativeSignIn() {
  // the app signs in to the Home Assistant connected in Settings (native.ha), and only that one (#50)
  if (!haHosted()) { toast('Connect Home Assistant first'); return renderAccount(); }
  try {
    const t = await nCall('auth.signIn');
    localStorage.removeItem('feedme.local'); // signing in here means syncing here
    wsReset(); AC.user = null; AC.last = 0; AC.err = ''; AC.newer = 0; AC.stored = 0; syncLogSet({ since: Date.now() });
    haSave({ native: 1, access_token: t.access_token, expires: t.expires });
    renderAccount(); render(); sync(); homeTick();
  } catch (e) { toast(e.message); renderAccount(); }
}
// A short-lived WebSocket to HA (user data is only reachable there); it closes itself after a quiet spell.
let wsP = null, wsIdle, wsGen = 0; // wsGen: which socket wsP is (a dropped one mustn't clear a newer one's)
// A Home Assistant that stops answering mustn't hold sync up for ever (AC.busy would never clear): connecting and
// signing in get WS_CONNECT ms; while a request waits, HA has WS_REPLY ms to say anything (any message counts, so the
// parallel reads of a big sync can arrive one by one), plus 1 s per 100 KB this page sends, for a big write to go
// out. Then every waiting call fails and the socket is closed. So a hung or unreachable HA shows an error within
// 15 s (#59), and the outbox tries again later.
let WS_CONNECT = 10e3, WS_REPLY = 10e3; // let: scripts/check-storage.mjs shortens them
function wsOpen(force) {
  if (wsP) return wsP;
  wsP = haToken(force).then(token => new Promise((res, rej) => {
    const ws = new WebSocket(haBase().replace(/^http/, 'ws') + '/api/websocket'), pend = new Map(), me = ++wsGen; let id = 1;
    // a socket that stops answering is dropped at once: the next call opens a new one, not wait for this one to close
    const drop = () => { if (me === wsGen) { wsGen++; wsP = null; } ws.close(); };
    const slow = what => Object.assign(new Error(`Home Assistant didn't answer (${what})`), { name: 'TimeoutError' });
    let due = 0, dog = 0; // when HA must have said something by, while anything waits; the watchdog's timer
    const watch = () => {
      clearTimeout(dog); if (!pend.size) return;
      dog = setTimeout(() => {
        if (!pend.size) return;
        if (Date.now() < due) return watch();
        const what = pend.values().next().value.type;
        pend.forEach(p => p.no(slow(what))); pend.clear(); drop();
      }, Math.max(0, due - Date.now()));
    };
    const conn = {
      send: msg => new Promise((ok, no) => {
        const i = id++, body = JSON.stringify({ ...msg, id: i }), by = Date.now() + WS_REPLY + body.length / 100;
        due = pend.size ? Math.max(due, by) : by;
        pend.set(i, { type: msg.type, ok, no }); watch();
        try { ws.send(body); } catch (e) { pend.get(i)?.no(e); pend.delete(i); watch(); }
      }),
      close: () => ws.close(),
    };
    const connTimer = setTimeout(() => { rej(slow('connecting')); drop(); }, WS_CONNECT);
    ws.onmessage = e => {
      let m; try { m = JSON.parse(e.data); } catch { return; }
      if (m.type === 'auth_required') ws.send(JSON.stringify({ type: 'auth', access_token: token }));
      else if (m.type === 'auth_ok') { clearTimeout(connTimer); res(conn); }
      else if (m.type === 'auth_invalid') { rej(authErr('Your Home Assistant sign-in expired')); ws.close(); }
      else if (m.type === 'result') { const p = pend.get(m.id); pend.delete(m.id); p && (m.success ? p.ok(m.result) : p.no(new Error(m.error?.message || 'Home Assistant said no'))); }
      if (pend.size) { due = Math.max(due, Date.now() + WS_REPLY); watch(); } else clearTimeout(dog); // HA is there
    };
    ws.onerror = () => rej(new Error("Can't reach Home Assistant"));
    ws.onclose = () => { clearTimeout(connTimer); clearTimeout(dog); if (me === wsGen) wsP = null; rej(new Error("Can't reach Home Assistant")); pend.forEach(p => p.no(new Error('Lost the connection to Home Assistant'))); pend.clear(); };
  }));
  const p = wsP;
  p.catch(() => { if (wsP === p) wsP = null; });
  return p;
}
// Signing out or in: the open socket is authenticated as whoever was signed in, so it must not carry the next
// person's sync (it would read and write the previous person's profile). Close it; the next call opens a new one.
function wsReset() {
  clearTimeout(wsIdle);
  const p = wsP; wsGen++; wsP = null;
  p?.then(c => c.close(), () => {});
}
async function haCall(msg) {
  for (let i = 0; ; i++) {
    try {
      const c = await wsOpen(i > 0); clearTimeout(wsIdle);
      const r = await c.send(msg);
      wsIdle = setTimeout(() => c.close(), 20e3);
      return r;
    } catch (e) { if (e.auth && i === 0) continue; throw e; }
  }
}
// What waits for Home Assistant (the Home outbox, sync's) tries again on its own after a failure: in `first` ms, then
// twice that, and so on, up to `max` apart, until a try works (ok). Coming back on screen or onto a network tries at
// once (and starts the waits over).
function retrier(run, first, max) {
  let tries = 0, timer = 0;
  return {
    ok() { tries = 0; clearTimeout(timer); timer = 0; },
    failed() { clearTimeout(timer); timer = setTimeout(() => { timer = 0; run(); }, Math.min(max, first * 2 ** tries++)); },
    get waiting() { return !!timer; },
  };
}

// --- Home: the household's event stream (#67) ---
// Apps on Home Assistant publish events onto a Local To-do list (todo.home_feed); everyone signed in sees them in a
// built-in feed, Home, which isn't a subscription: it can't be unsubscribed and is never synced. The format and the
// publisher are the Home Feed project's (github.com/paulgibeault/home-feed): home-feed.js is copied in below as it
// is, minus its exports (scripts/check-home.mjs checks the copy against the project's, when it's on this machine).
// Feed Me also publishes: sharing an article with a person is an activity event with to: [their HA user id].
const HF = (() => {
// ---- home-feed.js (copied; don't edit here) ----
  // Home Feed: a household event stream that apps write to and Feed Me shows as a built-in feed, "Home".
  // Copy this file into an app (like ha.js); it has no dependencies. The format is in README.md.
  //
  // Storage: a Home Assistant Local To-do list, todo.home_feed. One item per event: summary = the title (so HA's
  // to-do card is readable), description = the body, then the event as JSON in an HTML comment. Any HA account can
  // add, change and remove to-do items, so every family member's apps can publish.
  //
  // Publishers are stateless: they work out the events they should have on the list from their own data and call
  // sync(prefix, events). Items under that prefix are then added, changed or removed to match. Every device computes
  // the same set, so it doesn't matter which device publishes, or how often.

  const ENTITY = 'todo.home_feed';
  const LIST_NAME = 'Home Feed';
  const MARK = '<!--home-feed ', END = ' -->';
  const DAY = 864e5;
  const ACTIVITY_DAYS = 14; // how long activity stays when the publisher doesn't say

  // --- the event ---
  // Fields: see README.md. Normalized so two devices produce identical JSON for the same event.
  function normalize(ev, source) {
    if (!ev?.key) throw new Error('home-feed: every event needs a key');
    if (!ev.title) throw new Error('home-feed: every event needs a title');
    const t = Math.round(ev.t ?? Date.now());
    const kind = ev.kind === 'nudge' ? 'nudge' : 'activity';
    const o = {
      v: 1, src: source.id, srcName: source.name || source.id, key: String(ev.key), kind, t,
      title: String(ev.title).slice(0, 200),
    };
    if (source.icon) o.icon = source.icon;
    if (ev.icon) o.icon = ev.icon;
    if (ev.body) o.body = String(ev.body).slice(0, 4000);
    if (ev.from) o.from = Math.round(ev.from);
    const until = ev.until ?? (kind === 'activity' ? t + ACTIVITY_DAYS * DAY : 0);
    if (until) o.until = Math.round(until);
    if (ev.by) o.by = String(ev.by);
    if (Array.isArray(ev.to) && ev.to.length) o.to = ev.to.map(String);
    if (ev.link) o.link = String(ev.link);
    if (ev.image) o.image = String(ev.image);
    const actions = (ev.actions || []).filter(a => a?.label && (a.url || a.call)).slice(0, 4)
      .map(a => a.url ? { label: String(a.label), url: String(a.url) } : { label: String(a.label), call: a.call, ...(a.confirm ? { confirm: String(a.confirm) } : {}) });
    if (actions.length) o.actions = actions;
    // optional: what only apps that know this source read (Feed Me's shares: the article's feed, video or episode)
    if (ev.data && typeof ev.data === 'object' && !Array.isArray(ev.data)) o.data = ev.data;
    return o;
  }

  // To-do item fields for an event.
  function encode(ev) {
    const json = JSON.stringify(ev).replace(/>/g, '\\u003e'); // keeps "-->" out of the comment
    const by = ev.by ? ` · ${ev.by}` : '';
    return { summary: `${ev.icon ? ev.icon + ' ' : ''}${ev.title}`, description: `${ev.srcName}${by}${ev.body ? '\n\n' + ev.body : ''}\n\n${MARK}${json}${END}` };
  }

  // An item back to its event; null for an item that isn't one (added by hand in HA).
  function decode(item) {
    const d = item?.description || '', i = d.indexOf(MARK);
    if (i < 0) return null;
    try {
      const ev = JSON.parse(d.slice(i + MARK.length, d.lastIndexOf(END)));
      if (ev?.v !== 1 || !ev.src || !ev.key) return null;
      return { ...ev, uid: item.uid, done: item.status === 'completed' };
    } catch { return null; }
  }

  // Is it showing right now, and for this person ({ id, name } of their HA account)?
  function visible(ev, now = Date.now(), user = null) {
    if (ev.done) return false;
    if (ev.from && ev.from > now) return false;
    if (ev.until && ev.until <= now) return false;
    if (ev.to?.length && user) {
      const me = [user.id, user.name].filter(Boolean).map(s => String(s).toLowerCase());
      if (!ev.to.some(x => me.includes(String(x).toLowerCase()))) return false;
    }
    return true;
  }

  const same = (a, b) => JSON.stringify(a) === JSON.stringify(b);
  const strip = ({ uid: _u, done: _d, ...ev }) => ev;

  // --- publishing ---
  // send: the app's HA WebSocket send(msg) → Promise of the result (house-plants' Connection.send).
  // source: { id: 'house-plants', name: 'House Plants', icon: '🪴' }.
  class Publisher {
    constructor({ send, source, entity = ENTITY }) {
      Object.assign(this, { send, source, entity });
      this.chain = Promise.resolve();
      this.missing = false;
    }

    // Every item on the list (raw), and this source's events.
    async items() {
      const r = await this.send({ type: 'todo/item/list', entity_id: this.entity });
      return r?.items || [];
    }
    call(service, data) {
      return this.send({ type: 'call_service', domain: 'todo', service, service_data: data, target: { entity_id: this.entity } });
    }

    // Make this source's events whose key starts with `prefix` exactly `events`. One at a time, in order.
    sync(prefix, events) {
      const run = this.chain.then(() => this.#sync(prefix, events));
      this.chain = run.catch(() => {});
      return run;
    }
    async #sync(prefix, events) {
      let items;
      try { items = await this.items(); }
      catch (e) {
        // No list yet: an admin creates it from Feed Me (or Settings → To-do lists → Local To-do "Home Feed").
        if (/not found|unknown entity|entity_not_found/i.test(e.message) || e.code === 'not_found') { this.missing = true; return { missing: true }; }
        throw e;
      }
      this.missing = false;
      const want = new Map(events.map(ev => normalize(ev, this.source)).map(ev => {
        if (!ev.key.startsWith(prefix)) throw new Error(`home-feed: key ${ev.key} isn't under ${prefix}`);
        return [ev.key, ev];
      }));
      const have = new Map(), extra = [];
      for (const it of items) {
        const ev = decode(it);
        if (!ev || ev.src !== this.source.id || !ev.key.startsWith(prefix)) continue;
        if (have.has(ev.key)) extra.push(ev.uid); // two devices published at once: keep one
        else have.set(ev.key, ev);
      }
      let added = 0, changed = 0, removed = 0;
      for (const [key, ev] of want) {
        const old = have.get(key);
        if (!old) { const o = encode(ev); await this.call('add_item', { item: o.summary, description: o.description }); added++; continue; }
        if (old.done || !same(strip(old), ev)) {
          const o = encode(ev);
          await this.call('update_item', { item: old.uid, rename: o.summary, description: o.description, status: old.done ? 'needs_action' : undefined });
          changed++;
        }
      }
      const gone = [...extra, ...[...have.values()].filter(ev => !want.has(ev.key)).map(ev => ev.uid)];
      if (gone.length) { await this.call('remove_item', { item: gone }); removed = gone.length; }
      return { added, changed, removed };
    }

    // One event, replacing any with the same key from this source.
    post(ev) { return this.sync(ev.key, [ev]); }
    // Take back an event (or every event under a prefix).
    retract(key) { return this.sync(key, []); }
  }

  // Old events (past `until`, or done) and hand-added items that were ticked off: what a reader may clear away.
  function expired(items, now = Date.now(), grace = 36e5) {
    return items.filter(it => {
      const ev = decode(it);
      if (!ev) return false;
      return ev.done || (ev.until && ev.until < now - grace);
    }).map(it => it.uid);
  }
// ---- end of home-feed.js ----
  return { ENTITY, LIST_NAME, normalize, encode, decode, visible, Publisher, expired };
})();
const HOME = { id: 'home', url: 'ha:' + HF.ENTITY, title: 'Home', folder: '', siteUrl: '', home: true, error: '' };
// Home is there for everyone signed in to Home Assistant on this phone ("Don't sync on this phone" is about
// subscriptions and stars; Home was never synced).
const homeOn = () => !!NAUTH && !!AC.auth && haHosted();
// Relative links in events (/local/house-plants/…) are on Home Assistant, not on this page.
const homeBase = () => haBase() + '/';
let homeUser = null, homePruned = 0, homeCreated = 0;
const homeMe = async () => (homeUser ||= await haCall({ type: 'auth/current_user' }));
const homeMissing = e => /not found|unknown entity|entity_not_found/i.test(e?.message || '');
// An item to its event; an item added by hand in HA (the to-do card, or Assist: "add … to Home Feed") is a note from
// Home Assistant until someone ticks it off. Whatever the list holds is data: fields are coerced, never trusted.
function homeDecode(it) {
  if (!isObj(it)) return null;
  const d = typeof it.description === 'string' ? it.description : '';
  const ev = HF.decode({ ...it, description: d });
  if (ev) return ev.title ? ev : null;
  if (d.includes('<!--home-feed ') || it.status === 'completed') return null;
  return { src: 'ha', srcName: 'Home Assistant', key: 'item:' + it.uid, kind: 'activity', title: String(it.summary || ''), body: d, hand: true };
}
// Plain text: "- " lines become a list, other lines paragraphs. Escaped here, and sanitize()d after.
function homeHtml(body) {
  let h = '', ul = false;
  for (const line of String(body || '').split('\n')) {
    if (!line.trim()) continue;
    const li = /^\s*[-•]\s+(.*)$/.exec(line);
    if (li && !ul) { h += '<ul>'; ul = true; } else if (!li && ul) { h += '</ul>'; ul = false; }
    h += li ? `<li>${esc(li[1])}</li>` : `<p>${esc(line)}</p>`;
  }
  return h + (ul ? '</ul>' : '');
}
// An event's buttons: a link (http/https only, relative ones on HA) or an HA service call, at most 4.
const HA_NAME = /^[a-z_][a-z0-9_]*$/;
function homeActions(list) {
  return (Array.isArray(list) ? list : []).slice(0, 4).map(x => {
    if (!isObj(x) || typeof x.label !== 'string' || !x.label.trim()) return null;
    const label = x.label.trim().slice(0, 60);
    if (typeof x.url === 'string') { const url = safeUrl(x.url, homeBase()); return url ? { label, url } : null; }
    const c = x.call;
    if (!isObj(c) || !HA_NAME.test(c.domain || '') || !HA_NAME.test(c.service || '')) return null;
    return { label, call: { domain: c.domain, service: c.service, ...(isObj(c.data) ? { data: c.data } : {}), ...(isObj(c.target) ? { target: c.target } : {}) },
      confirm: typeof x.confirm === 'string' ? x.confirm.slice(0, 300) : '' };
  }).filter(Boolean);
}
// What a share carries for Feed Me (home-feed.js's optional data, from sendTo): the video, the episode and the feed
// it's from. Data from the list, so every field is checked. A share from a build before data: a YouTube link plays.
function homeShareMedia(ev, link) {
  const d = isObj(ev.data) ? ev.data : {}, fd = isObj(d.feed) ? d.feed : {};
  const video = ytValid(syncStr(d.video)) || ytId(link), audio = video ? '' : safeUrl(syncStr(d.audio));
  const feedUrl = safeUrl(syncStr(fd.url));
  return { video, audio, dur: audio && typeof d.dur === 'number' && Number.isFinite(d.dur) && d.dur > 0 ? Math.round(d.dur) : 0,
    mediaVideo: !!audio && d.mediaVideo === true, feed: feedUrl ? { url: feedUrl, title: syncStr(fd.title).slice(0, 120) } : null };
}
// A share's feed, to follow from the reader: null once this person follows it.
function homeFollowable(a) {
  const fd = a?.home?.share && a.home.feed;
  return fd?.url && !S.feedMap.has(hash(fd.url)) && !S.feeds.some(f => f.url === fd.url) ? fd : null;
}
// "Follow Calvin": the feed in Add, found and shown first, as for an address pasted there
function homeFollow(a) {
  const fd = homeFollowable(a); if (!fd) return;
  openAdd(fd.url);
  $('#add-form').requestSubmit($('#add-go'));
}
// A notification's link (feedme://home/<event key>, homeNotify) opens that item in Home. Home loads on its own
// schedule, so an item that isn't here yet is waited for: Home loads again every few seconds until it arrives, for up
// to HOME_WAIT, and then it opens (no error meanwhile; if it never comes, Home stays open with a note).
const HOME_WAIT = 45e3;
let homeWant = null; // { key, until, retry }
const homeItem = key => [...S.articles.values()].find(a => a.feedId === HOME.id && a.home?.key === key) || null;
function openHomeView() {
  closeReader();
  if (S.view.type !== 'feed' || S.view.id !== HOME.id) setView({ type: 'feed', id: HOME.id });
}
function homeShow(a) {
  if (homeOn()) openHomeView();
  selectArticle(a.id); // (read, and the list Unread only: it isn't in the list, and opens all the same)
}
function openHomeItem(key) {
  homeWantStop();
  const a = key && homeItem(key);
  if (a) return homeShow(a);
  if (homeOn()) openHomeView();
  if (!key) return;
  homeWant = { key, until: Date.now() + HOME_WAIT, retry: 0 };
  homeTick();
  homeWantLater();
}
function homeWantStop() { if (homeWant) clearTimeout(homeWant.retry); homeWant = null; }
function homeWantLater() {
  const w = homeWant; if (!w) return;
  clearTimeout(w.retry);
  if (Date.now() > w.until) {
    homeWantStop();
    if (homeOn()) { openHomeView(); toast("It isn't in Home yet: it shows there when it arrives"); }
    return;
  }
  w.retry = setTimeout(() => { if (homeWant === w) { homeTick(); homeWantLater(); } }, 3000);
}
// after each Home load (refreshHome): the waited-for item, once it's here, opens (after this load has drawn the list)
function homeWantCheck() {
  const w = homeWant, a = w && homeItem(w.key); if (!a) return;
  homeWantStop();
  setTimeout(() => { if (S.articles.has(a.id)) homeShow(a); }, 0);
}
// The first admin to open Feed Me makes the list: the app runs HA's Local To-do config flow for a list named
// "Home Feed" (→ todo.home_feed). That's its own fixed call (ha.createHomeFeed): the page can't start any other flow.
async function homeCreate() {
  if (Date.now() - homeCreated < 6e4) throw new Error('Setting up Home…');
  homeCreated = Date.now();
  if (!await nCall('ha.createHomeFeed', {})) throw new Error("Home Assistant didn't make the Home Feed list");
}
async function refreshHome() {
  if (!homeOn()) return 0;
  const me = await homeMe();
  let r;
  try { r = await haCall({ type: 'todo/item/list', entity_id: HF.ENTITY }); }
  catch (e) {
    if (!homeMissing(e)) throw e;
    if (!me.is_admin) throw new Error('Not set up yet: it starts when an admin opens Feed Me');
    await homeCreate();
    for (let i = 0; ; i++) { // the new list takes a moment to appear
      await new Promise(ok => setTimeout(ok, 1000));
      try { r = await haCall({ type: 'todo/item/list', entity_id: HF.ENTITY }); break; } catch (e2) { if (!homeMissing(e2) || i >= 5) throw e2; }
    }
  }
  const now = Date.now(), seen = new Set(), items = Array.isArray(r?.items) ? r.items : [];
  let added = 0;
  for (const it of items) {
    const ev = homeDecode(it);
    if (!ev || !HF.visible(ev, now, me)) continue;
    const id = 'home:' + hash(String(ev.src) + '|' + String(ev.key));
    if (seen.has(id)) continue;
    seen.add(id);
    const mine = !!(ev.by && me?.name && String(ev.by).toLowerCase() === me.name.toLowerCase());
    let a = S.articles.get(id);
    if (!a) {
      // Your own doings arrive read: the feed is for what the rest of the house did.
      // A nudge is dated when it turns up here (its day starts at midnight); activity when it happened.
      a = { id, feedId: HOME.id, read: mine, starred: false, added: now, raw: '', video: '', audio: '', dur: 0, date: ev.kind === 'nudge' || ev.hand ? now : Math.min(now, validTime(ev.t) || now) };
      S.articles.set(id, a); invalidateDups(); if (!mine) added++;
    }
    const sig = JSON.stringify(ev);
    if (a.hsig !== sig) {
      const link = safeUrl(typeof ev.link === 'string' ? ev.link : '', homeBase()), share = ev.src === 'feed-me';
      const c = sanitize(homeHtml(ev.body), link || homeBase());
      const from = String(ev.srcName || ev.src), by = ev.by ? String(ev.by) : '';
      Object.assign(a, {
        hsig: sig, title: ((ev.icon ? String(ev.icon) + ' ' : '') + String(ev.title)).slice(0, 300), link,
        author: share && by ? `Shared by ${by} · ${from}` : from + (by ? ' · ' + by : ''), html: c.html, words: c.words,
        text: String(ev.body || '').split('\n').map(l => l.replace(/^\s*[-•]\s+/, '').trim()).filter(Boolean).join('; ').slice(0, 400),
        image: safeUrl(typeof ev.image === 'string' ? ev.image : '', link || homeBase()),
        // share: an article someone sent (it reads like any article); cut: its text was cut short (the link has the rest);
        // key: the event's, for the link in its notification (feedme://home/<key>); feed: the feed it's from, to follow
        home: { src: String(ev.src), srcName: from, key: String(ev.key), kind: ev.kind === 'nudge' ? 'nudge' : 'activity', share, cut: share && /…$/.test(String(ev.body || '')), actions: homeActions(ev.actions), feed: null },
      });
      // a video or an episode someone sent plays here, whether or not this person follows its feed
      if (share) { const m = homeShareMedia(ev, link); Object.assign(a, { video: m.video, audio: m.audio, dur: m.dur }); a.home.feed = m.feed; if (m.mediaVideo) a.mediaVideo = true; else delete a.mediaVideo; }
      if (!ev.hand && ev.kind !== 'nudge') a.date = Math.min(now, validTime(ev.t) || a.date);
      markDirty(a);
      if (S.selectedId === id) renderReader();
    }
    a.lastSeen = now;
  }
  homeWantCheck(); // a notification's item, waiting for this load
  // Resolved, expired or taken back: gone from the feed (unless starred, or open right now).
  const dels = [];
  for (const a of S.articles.values()) if (a.feedId === HOME.id && !seen.has(a.id) && !a.starred && a.id !== S.selectedId) dels.push(a.id);
  if (dels.length) { dels.forEach(id => S.articles.delete(id)); invalidateDups(); DB.write([], dels); }
  HOME.error = ''; HOME.lastFetched = now;
  // Tidy the list: events past their time (an hour's grace) or ticked off in HA. Any device may; at most hourly.
  if (now - homePruned > 36e5) {
    homePruned = now;
    const old = HF.expired(items.filter(isObj), now);
    if (old.length) haCall({ type: 'call_service', domain: 'todo', service: 'remove_item', service_data: { item: old }, target: { entity_id: HF.ENTITY } }).catch(() => {});
  }
  homeFlush();
  return added;
}
// Between full refreshes: Home every minute while Feed Me is on screen, and when it comes back.
let homeBusy = false;
async function homeTick() {
  if (!homeOn() || document.hidden || homeBusy || S.refreshing) return;
  homeBusy = true;
  try { await refreshHome(); } catch (e) { HOME.error = e.message; homeFlush(); }
  finally { homeBusy = false; renderNav(); renderList({ bg: true }); }
}
// An event's link, or a link button: http(s) only, in the browser sheet. No sign-in goes with it: the app's tokens
// stay in the app (the web app's hand-over, #hv-signin=…, isn't used here).
function homeOpen(url) {
  const u = safeUrl(url, homeBase()); if (!u) return;
  flush(); savePlace();
  window.open(u, '_blank', 'noopener');
}
// A call button runs the HA service as the person tapping it, always after they confirm what it does.
async function homeAction(a, i) {
  const x = a?.home?.actions?.[i]; if (!x) return;
  if (!a.read) { a.read = true; markDirty(a); updateItem(a); scheduleNavOnly(); updateReaderBar(); }
  if (x.url) return homeOpen(x.url);
  const c = x.call; if (!c) return;
  const on = ['entity_id', 'device_id', 'area_id', 'floor_id', 'label_id'].flatMap(k => [c.target?.[k]].flat()).filter(e => typeof e === 'string');
  const what = `${c.domain}.${c.service}${on.length ? ' on ' + on.join(', ') : ''}`;
  if (!await askConfirm({ title: x.label, body: `${x.confirm ? x.confirm + ' ' : ''}This runs ${what} in Home Assistant, as you.`, confirmLabel: x.label })) return;
  try {
    await haCall({ type: 'call_service', domain: c.domain, service: c.service, service_data: c.data || {}, ...(c.target ? { target: c.target } : {}) });
    toast(`${x.label}: done`); setTimeout(homeTick, 1500);
  } catch (e) { toast(e.message); }
}

// --- sending an article to someone at home ---
// It's published to Home as an activity event for them alone (to: [their HA user id]), with the article's title,
// link, picture and text; then, unless Settings says not to, their phone gets a Home Assistant notification. Sends
// wait in an outbox (feedme.homeOut) until Home Assistant can be reached, and go out on their own: on the next Home
// refresh (every minute while Feed Me is open, and when it comes back), or when the network does.
const SHARE_CAP = 4000; // home-feed.js keeps this much of an event's body; a longer article goes as its start, with its link
const HOME_OUT = 'feedme.homeOut', HOME_PEOPLE = 'feedme.homePeople';
// An article's HTML as the plain text an event carries: paragraphs, and "- " list items. Parsed inert (DOMParser).
function homeText(html) {
  const doc = new DOMParser().parseFromString(`<body>${html || ''}</body>`, 'text/html');
  doc.querySelectorAll('script,style,noscript,template,figure,iframe,video,audio,img,picture,svg,button,form').forEach(e => e.remove());
  doc.querySelectorAll('br').forEach(e => e.replaceWith('\n'));
  doc.querySelectorAll('li').forEach(e => { e.prepend('\n- '); e.append('\n'); });
  doc.querySelectorAll('p,div,h1,h2,h3,h4,h5,h6,blockquote,pre,ul,ol,dl,dt,dd,tr,table,section,article,header,footer,aside').forEach(e => { e.prepend('\n\n'); e.append('\n\n'); });
  return (doc.body.textContent || '').replace(/[ \t\r\f\v ]+/g, ' ').replace(/ ?\n ?/g, '\n').replace(/\n{3,}/g, '\n\n')
    .replace(/(?<=(?:^|\n)- [^\n]*)\n\n(?=- )/g, '\n').trim(); // a list's items line by line
}
function shareBody(a) {
  const t = homeText(a.full || a.html) || String(a.text || '');
  if (t.length <= SHARE_CAP) return t;
  let s = t.slice(0, SHARE_CAP - 3);
  const p = s.lastIndexOf('\n'); s = p > SHARE_CAP / 2 ? s.slice(0, p) : s.replace(/\s+\S*$/, '');
  return s.trimEnd() + '\n…';
}
// The people to send to: Home Assistant's person entities with an account, but you. Kept on this phone, so sending
// works away from home too.
async function homePeople(fresh) {
  if (!fresh) return lsGet(HOME_PEOPLE, []);
  const me = await homeMe(), st = await haCall({ type: 'get_states' });
  const list = (Array.isArray(st) ? st : []).filter(s => /^person\./.test(s?.entity_id) && isObj(s.attributes) && typeof s.attributes.user_id === 'string' && s.attributes.user_id && s.attributes.user_id !== me.id)
    .map(s => ({ id: s.attributes.user_id, name: syncStr(s.attributes.friendly_name) || s.entity_id.slice(7),
      trackers: (Array.isArray(s.attributes.device_trackers) ? s.attributes.device_trackers : []).filter(t => typeof t === 'string' && /^device_tracker\.[a-z0-9_]+$/.test(t)) }))
    .sort((x, y) => x.name.localeCompare(y.name));
  lsSet(HOME_PEOPLE, list);
  return list;
}
let sendFor = null;
async function openSend(a = S.articles.get(S.selectedId)) {
  if (!a || !homeOn()) return;
  sendFor = a.id;
  const d = $('#dlg-send'), draw = (list, note) => {
    $('#sd-list').innerHTML = list.map(p => `<button type="button" class="mitem" data-uid="${esc(p.id)}">${esc(p.name)}</button>`).join('')
      || `<p class="hint">${esc(note || 'Looking for people at home…')}</p>`;
  };
  $('#sd-what').textContent = a.title || '';
  draw(await homePeople(false));
  if (!d.open) d.showModal();
  try { const list = await homePeople(true); if (sendFor === a.id) draw(list, 'Nobody else at home has a Home Assistant account.'); }
  catch (e) { if (sendFor === a.id && !lsGet(HOME_PEOPLE, []).length) draw([], `Can't reach Home Assistant: ${e.message}`); }
}
function sendTo(a, p) {
  if (!a || !p?.id) return Promise.resolve(false);
  const f = S.feedMap.get(a.feedId), link = safeUrl(a.link || '');
  const me = homeUser || AC.user || null;
  // for Feed Me at the other end (home-feed.js data): the feed it's from (a share sent on: the one it came from), so
  // they can follow it, and the video or the episode, so it plays there without following it
  const fd = f?.home ? a.home?.feed : f, feedUrl = safeUrl(fd?.url || ''), audio = !a.video && safeUrl(a.audio || '');
  const data = { ...(feedUrl ? { feed: { url: feedUrl, title: String(fd.title || '').slice(0, 120) } } : {}), ...(ytValid(a.video) ? { video: a.video } : {}),
    ...(audio ? { audio, ...(a.dur > 0 ? { dur: Math.round(a.dur) } : {}), ...(a.mediaVideo ? { mediaVideo: true } : {}) } : {}) };
  const job = {
    at: Date.now(), user: me?.id || lsGet('feedme.acct', {}).userId || '', to: p.name, trackers: p.trackers || [], alert: S.settings.shareAlert !== false,
    src: { id: 'feed-me', name: ((f?.home ? a.home?.srcName : f?.title) || host(link) || 'Feed Me').slice(0, 80) },
    ev: { key: 'share:' + Date.now().toString(36) + Math.random().toString(36).slice(2, 8), kind: 'activity', t: Date.now(), title: a.title || '(untitled)',
      to: [p.id], ...(link ? { link } : {}), ...(/^https:/i.test(a.image || '') ? { image: a.image } : {}), body: shareBody(a), ...(Object.keys(data).length ? { data } : {}) },
  };
  lsSet(HOME_OUT, [...lsGet(HOME_OUT, []), job]);
  toast(`Sending to ${p.name}…`);
  return homeFlush().then(() => {
    const ok = !lsGet(HOME_OUT, []).some(j => j.ev?.key === job.ev.key);
    toast(ok ? `Sent to ${p.name}` : `${p.name} gets it when Feed Me next reaches Home Assistant`);
    return ok;
  });
}
// Each send: published (once: a retry after a lost answer replaces it, by its key), then the alert, then it's done.
// While some wait, a failed try is tried again after 3 s, 6 s, 12 s… up to a minute apart.
let homeFlushing = null;
const homeRetry = retrier(() => homeFlush(), 3e3, 60e3);
function homeFlush() {
  if (homeFlushing) return homeFlushing;
  if (!homeOn() || !lsGet(HOME_OUT, []).length) return Promise.resolve();
  homeFlushing = (async () => {
    try {
      for (let q; (q = lsGet(HOME_OUT, [])).length;) {
        const job = q[0], me = await homeMe();
        const done = () => lsSet(HOME_OUT, lsGet(HOME_OUT, []).filter(j => j !== job && j.ev?.key !== job.ev?.key));
        // from another person's sign-in on this phone, or too old to show (activity lasts 14 days): dropped
        if (!isObj(job) || !isObj(job.ev) || (job.user && job.user !== me.id) || Date.now() - (job.at || 0) > 13 * 864e5) { done(); continue; }
        if (!job.sent) {
          const r = await new HF.Publisher({ send: haCall, source: job.src }).post({ ...job.ev, by: me.name });
          if (r?.missing) throw new Error("Home isn't set up yet: it starts when an admin opens Feed Me");
          lsSet(HOME_OUT, lsGet(HOME_OUT, []).map(j => j.ev?.key === job.ev.key ? { ...j, sent: 1 } : j));
        }
        if (job.alert) await homeNotify(job, me).catch(() => {});
        done();
      }
      HOME.outErr = ''; homeRetry.ok();
    } catch (e) {
      HOME.outErr = e.message; homeRetry.failed();
    } finally { homeFlushing = null; }
  })();
  return homeFlushing;
}
// The alert: the recipient's Home Assistant mobile app, found from their person entity's device trackers
// (device_tracker.<phone> → notify.mobile_app_<phone>, if that service exists). None found: nothing, quietly.
async function homeNotify(job, me) {
  const svc = await haCall({ type: 'get_services' }), url = 'feedme://home/' + encodeURIComponent(String(job.ev.key)); // the item itself (openHomeItem)
  const names = (job.trackers || []).map(t => 'mobile_app_' + String(t).replace(/^device_tracker\./, '')).filter(n => HA_NAME.test(n) && isObj(svc?.notify?.[n]));
  for (const service of names) {
    await haCall({ type: 'call_service', domain: 'notify', service, service_data: {
      title: `${me.name} sent you an article`, message: String(job.ev.title),
      data: { url, clickAction: url, group: 'feed-me' },
    } }).catch(() => {});
  }
}

// --- what follows the person ---
// The profile (user data key feed_me) is { v, at, feeds, gone, stars, chunks }. Its format only ever grows:
//  - Fields are added, never renamed or given a new meaning, so v stays the same for additions. v goes up only for a
//    change an older build would get wrong if it went on merging feeds and stars as it does.
//  - Whatever this build doesn't know (a top-level key, a field of a feed) is kept and written back as it came.
//  - A profile with a higher v than SYNC_V is never overwritten wholesale: feeds and stars still merge, its v and
//    everything else stay, and Settings asks for an update (AC.newer).
// v2 (#58): starred articles keep their full text, so they moved out of the profile into STAR_N bucket keys
// (feed_me.s.00 …), each gzipped and well under HA's 4 MiB message cap, and `chunks` indexes them. An older build
// would get that wrong (it sees none of those stars), hence v2. Inline `stars` is now an inbox: older builds still
// merge their stars there, and this build folds them into the buckets by time and empties it. See syncStars.
const SYNC_V = 2;
const SYNC_KEYS = new Set(['v', 'at', 'feeds', 'gone', 'stars', 'chunks']);
const syncV = r => Number.isInteger(r?.v) && r.v > 0 ? r.v : 0;
const isObj = x => !!x && typeof x === 'object' && !Array.isArray(x);
// a time from the profile: a number in ms, through #44's validTime; anything else is 0 ("never")
const syncTime = t => typeof t === 'number' ? validTime(t) : 0;
const syncStr = x => typeof x === 'string' ? x : '';
// When each field of a feed last changed (G10): folder, pair and priority have their own times (fat, pat, prat);
// title, url and siteUrl have theirs in ft. A field a later build adds gets its time in ft under its own name, so this
// build merges it by time without knowing it. A feed without ft (from before it, or written back by an older build,
// which drops ft) dates those fields from its at.
const FEED_FIELDS = ['url', 'title', 'folder', 'siteUrl', 'pair', 'priority', 'sitePair'];
const FEED_META = new Set(['id', 'at', 'fat', 'pat', 'prat', 'ft']);
const FT_OWN = { folder: f => folderAt(f), pair: f => pairAt(f), priority: f => priorityAt(f), sitePair: f => sitePairAt(f) };
const FT_KEY = { folder: 'fat', pair: 'pat', priority: 'prat' };
const fieldAt = (f, k) => FT_OWN[k] ? FT_OWN[k](f) : f.ft?.[k] ?? f.at ?? 0;
const ftOf = f => ({ title: fieldAt(f, 'title'), url: fieldAt(f, 'url'), siteUrl: fieldAt(f, 'siteUrl'), ...((f.sitePair || f.ft?.sitePair) ? { sitePair: fieldAt(f, 'sitePair') } : {}) });
const syncSig = f => JSON.stringify([f.url, f.title, f.folder || '', f.siteUrl || '', f.pair || '', f.priority ? 1 : 0, f.sitePair || '']);
const pubFeed = f => ({ id: f.id, url: f.url, title: f.title, folder: f.folder || '', siteUrl: f.siteUrl || '', ...(f.pair ? { pair: f.pair } : {}), ...(f.sitePair ? { sitePair: f.sitePair } : {}), ...(f.priority ? { priority: true } : {}), at: f.at || 0, fat: folderAt(f), pat: pairAt(f), prat: priorityAt(f), ft: ftOf(f) });
// when a feed's folder, pair, priority or sitePair last changed (older feeds without pat/prat/ft.sitePair never set them)
const folderAt = f => f.fat ?? f.at ?? 0;
const pairAt = f => f.pat ?? 0;
const priorityAt = f => f.prat ?? 0;
const sitePairAt = f => f.ft?.sitePair ?? 0;
// Called by saveFeeds: dates whatever changed in a feed's name, folder, pair, sitePair, priority or address, and removals.
function trackFeeds() {
  const prev = AC.sig; AC.sig = new Map(S.feeds.map(f => [f.id, syncSig(f)]));
  if (!prev || AC.applying) return;
  const gone = lsGet('feedme.gone', {}), now = Date.now(); let changed = false;
  for (const f of S.feeds) {
    const was = prev.get(f.id);
    if (was === AC.sig.get(f.id)) continue;
    const old = f.at; // a feed saved before folder/pair/priority times: dates from its last change
    const prevArr = was ? JSON.parse(was) : null;
    f.ft = { title: old || 0, url: old || 0, siteUrl: old || 0, ...f.ft }; // a feed from before ft: its fields date from its last change
    f.at = now; delete gone[f.id]; changed = true; syncOut('f:' + f.id);
    if (!prevArr || prevArr[0] !== f.url) f.ft.url = now;
    if (!prevArr || prevArr[1] !== f.title) f.ft.title = now;
    if (!prevArr || prevArr[3] !== (f.siteUrl || '')) f.ft.siteUrl = now;
    if (!prevArr || prevArr[2] !== (f.folder || '')) f.fat = now; else f.fat ??= old || 0;
    if (!prevArr || (prevArr[4] || '') !== (f.pair || '')) f.pat = now; else f.pat ??= old || 0;
    if (!prevArr ? !!f.priority : !!prevArr[5] !== !!f.priority) f.prat = now; else f.prat ??= 0;
    if (!prevArr ? !!f.sitePair : (prevArr[6] || '') !== (f.sitePair || '')) f.ft.sitePair = now;
  }
  for (const id of prev.keys()) if (!AC.sig.has(id)) { gone[id] = now; changed = true; syncOut('f:' + id); }
  if (changed) { lsSet('feedme.gone', gone); syncSoon(); }
}
// What's kept of a starred article, so it shows on another device even after its feed has moved on: all of it, the
// feed's text and the page's full text if it was fetched (in the gzipped star buckets).
function starSnap(a) {
  const s = { feedId: a.feedId, title: a.title, link: a.link || '', author: a.author || '', date: a.date, image: a.image || '', text: a.text || '' };
  if (a.video) s.video = a.video;
  if (a.audio) { s.audio = a.audio; s.dur = a.dur || 0; }
  if (a.html) s.html = a.html;
  if (a.full) s.full = a.full;
  return s;
}
// This device's star records (feedme.stars) are only { on, at }: the text is in the article itself, and 2,000
// full-text snapshots wouldn't fit in localStorage. Kept with no Home Assistant connected too (G11), so a star or
// unstar made before connecting is dated, and isn't undone by an older one from the profile.
function starChanged(a) {
  const st = lsGet('feedme.stars', {});
  st[a.id] = { on: a.starred ? 1 : 0, at: Date.now() };
  lsSet('feedme.stars', st); syncOut('s:' + a.id); syncSoon();
}

// --- what comes from the profile: every field checked for its type (fields this build doesn't know pass as they are) ---
function inFeed(f) {
  if (!isObj(f) || typeof f.id !== 'string' || !f.id || typeof f.url !== 'string' || !f.url) return null;
  const o = { ...f, title: syncStr(f.title), folder: syncStr(f.folder), siteUrl: syncStr(f.siteUrl), at: syncTime(f.at) };
  for (const k of ['fat', 'pat', 'prat']) if (k in f) o[k] = syncTime(f[k]);
  if ('pair' in f) o.pair = syncStr(f.pair);
  if ('sitePair' in f) o.sitePair = syncStr(f.sitePair);
  if (f.priority !== true) delete o.priority;
  if (isObj(f.ft)) o.ft = Object.fromEntries(Object.entries(f.ft).map(([k, t]) => [k, syncTime(t)])); else delete o.ft;
  return o;
}
function inSnap(x) {
  const o = { ...x }, s = k => { if (k in x) o[k] = syncStr(x[k]); };
  ['feedId', 'title', 'link', 'author', 'image', 'text', 'html', 'full', 'video', 'audio'].forEach(s);
  o.date = validTime(x.date);
  if ('dur' in x) o.dur = typeof x.dur === 'number' && Number.isFinite(x.dur) && x.dur > 0 ? x.dur : 0;
  return o;
}
function inStar(s) {
  if (!isObj(s)) return null;
  const o = { ...s, on: s.on ? 1 : 0, at: syncTime(s.at) };
  if (o.on && isObj(s.a)) o.a = inSnap(s.a); else delete o.a;
  return o;
}
const inGone = g => isObj(g) ? Object.fromEntries(Object.entries(g).map(([id, t]) => [id, syncTime(t)]).filter(([, t]) => t)) : {};
const inStars = st => isObj(st) ? Object.fromEntries(Object.entries(st).map(([id, s]) => [id, inStar(s)]).filter(([, s]) => s)) : {};

const newer = (a, b) => a && b ? ((a.at || 0) > (b.at || 0) ? a : b) : a || b;
// One feed from both sides, field by field: each field from the side that changed it last (ties: the newer feed).
// Fields only the profile has (from a newer build) are kept.
function mergeFeed(l, r) {
  if (!l || !r) return { ...(l || r) };
  const base = newer(l, r), f = { id: l.id }, ft = {};
  const keys = [...FEED_FIELDS, ...Object.keys(r).filter(k => !FEED_META.has(k) && !FEED_FIELDS.includes(k))];
  for (const k of keys) {
    const known = FEED_FIELDS.includes(k), tl = fieldAt(l, k), tr = fieldAt(r, k);
    const src = !known && !(k in l) ? r : tl > tr ? l : tr > tl ? r : base;
    if (k in src) f[k] = src[k];
    if (FT_KEY[k]) f[FT_KEY[k]] = fieldAt(src, k);
    else if (k === 'sitePair') { const t = fieldAt(src, k); if (t || src.sitePair) ft[k] = t; }
    else if (known || src.ft && k in src.ft) ft[k] = fieldAt(src, k);
  }
  for (const [k, t] of Object.entries(r.ft || {})) if (!(k in ft)) ft[k] = t; // a time a newer build keeps for a field it removed
  if (!f.pair) delete f.pair;
  if (!f.sitePair) delete f.sitePair;
  f.at = Math.max(l.at || 0, r.at || 0); f.ft = ft;
  return f;
}
function mergeSync(r) {
  r = isObj(r) ? r : {};
  const now = Date.now(), lf = new Map(S.feeds.map(f => [f.id, pubFeed(f)]));
  const rf = new Map((Array.isArray(r.feeds) ? r.feeds : []).map(inFeed).filter(Boolean).map(f => [f.id, f]));
  const lg = lsGet('feedme.gone', {}), rg = inGone(r.gone), feeds = [], gone = {};
  for (const id of new Set([...lf.keys(), ...rf.keys(), ...Object.keys(lg), ...Object.keys(rg)])) {
    const l = lf.get(id), r2 = rf.get(id), g = Math.max(lg[id] || 0, rg[id] || 0);
    const f = l || r2 ? mergeFeed(l, r2) : null;
    if (f && (f.at || 0) >= g) feeds.push(f);
    else if (g && now - g < 180 * 864e5) gone[id] = g;
  }
  // Enforce symmetric feed pairs after conflict merging (clears any half-dangling pointer).
  const byMerged = new Map(feeds.map(f => [f.id, f]));
  for (const f of feeds) {
    if (!f.pair) continue;
    const o = byMerged.get(f.pair);
    if (!o || o.id === f.id || o.pair !== f.id) delete f.pair;
  }
  // Validate sitePair: target must exist, not self, not a media feed; site feeds do not hold sitePair.
  for (const f of feeds) {
    if (!f.sitePair) continue;
    const t = byMerged.get(f.sitePair);
    const lf2 = S.feedMap.get(f.id), lt = S.feedMap.get(f.sitePair);
    const fIsSite = !!lf2 && !ytUrl(f) && !isShowFeed(lf2) && feedMedia().has(lf2.id) && !f.pair;
    const tIsMedia = !!t && (ytUrl(t) || (!!lt && isShowFeed(lt)));
    if (!t || t.id === f.id || tIsMedia || fIsSite) delete f.sitePair;
  }
  // the keys a newer build added, as they came; and its v, so it isn't overwritten wholesale. Stars: syncStars fills
  // in chunks and empties the inbox, stars.
  const rest = Object.fromEntries(Object.entries(r).filter(([k]) => !SYNC_KEYS.has(k)));
  return { v: Math.max(SYNC_V, syncV(r)), feeds, gone, stars: {}, chunks: {}, ...rest };
}
// Feeds and tombstones from a merged profile; and any star records it carries (syncStars applies its own).
function applySync(v) {
  const feeds = (Array.isArray(v.feeds) ? v.feeds : []).map(inFeed).filter(Boolean);
  const want = new Map(feeds.map(f => [f.id, f])), added = [];
  const before = new Map(); for (const f of S.feeds) if (f.folder) (before.get(f.folder) || before.set(f.folder, []).get(f.folder)).push(f.id);
  AC.applying = true;
  try {
    for (const f of [...S.feeds]) if (!want.has(f.id)) removeFeed(f.id);
    for (const w of feeds) {
      const furl = safeUrl(w.url), fsite = safeUrl(w.siteUrl || '');
      if (!furl) continue;
      const f = S.feedMap.get(w.id);
      const partner = w.pair ? want.get(w.pair) : null;
      const pair = partner && partner.pair === w.id ? w.pair : '';
      const st = w.sitePair ? want.get(w.sitePair) : null;
      const sitePair = st && st.id !== w.id && !ytUrl(st) ? w.sitePair : '';
      const prio = w.priority === true;
      const times = { at: w.at, fat: folderAt(w), pat: pairAt(w), prat: priorityAt(w), ft: ftOf(w) };
      if (f) {
        Object.assign(f, { url: furl, title: w.title, folder: w.folder, siteUrl: fsite, pair, ...times });
        if (sitePair) f.sitePair = sitePair; else delete f.sitePair;
        if (prio) f.priority = true; else delete f.priority;
      } else {
        const nf = { id: w.id, url: furl, title: w.title, folder: w.folder, siteUrl: fsite, pair, ...(sitePair ? { sitePair } : {}), ...(prio ? { priority: true } : {}), ...times, error: '' };
        S.feeds.push(nf); added.push(nf);
      }
    }
    saveFeeds();
  } finally { AC.applying = false; }
  followFolders(before);
  lsSet('feedme.gone', inGone(v.gone));
  applyStars(inStars(v.stars));
  return added;
}
// Star records (checked by inStar) onto this device: a star or unstar of an article it has, or the starred article
// itself, from its snapshot, when it doesn't have it.
function applyStars(stars) {
  let fresh = 0;
  for (const [id, s] of Object.entries(stars)) {
    const a = S.articles.get(id);
    if (a) { if (!!a.starred !== !!s.on) { a.starred = !!s.on; markDirty(a); } continue; }
    if (!s.on || !s.a) continue;
    const x = s.a, xlink = safeUrl(x.link || ''), clean = sanitize(x.html || (x.text ? `<p>${esc(x.text)}</p>` : ''), xlink);
    const art = { id, feedId: x.feedId, title: x.title || '(untitled)', link: xlink, author: x.author || '', date: x.date || Date.now(), raw: '', html: clean.html, text: (x.text || clean.text).slice(0, 400), words: clean.words,
      image: safeUrl(x.image || '', xlink, { localImg: true }), read: true, starred: true, added: Date.now(), lastSeen: Date.now(), video: ytValid(x.video), audio: safeUrl(x.audio || '', xlink), dur: x.dur || 0 };
    if (x.full) { const f = sanitize(x.full, xlink); art.full = f.html; art.fullWords = f.words; art.showFull = true; }
    S.articles.set(id, art); markDirty(art); fresh++;
  }
  if (fresh) invalidateDups();
}
// Two profiles hold the same thing whatever order their keys are in (HA keeps the order; a build's own may differ).
const syncCanon = x => JSON.stringify(x, (k, v) => isObj(v) ? Object.fromEntries(Object.keys(v).sort().map(k => [k, v[k]])) : v);
// The subscriptions a device had before accounts (or that someone set up by hand) count as theirs.
function customized() {
  if (!S.feeds.length) return false;
  if ([...S.articles.values()].some(a => a.starred)) return true;
  // feeds only ticked from the first-launch topics aren't a choice worth keeping over an account's own
  const topics = new Set(TOPICS().map(f => f.url));
  return !S.feeds.every(f => topics.has(f.url));
}
// Before another person's sign-in wipes this phone: asked, saying what goes, if there's anything to lose. Feeds and
// stars that reached Home Assistant are safe there; what's in the outbox (sign-out tried to send it) and what never
// syncs (read state, listening positions, downloaded articles) isn't.
function switchOk(was, me) {
  const n = syncPending(), who = was.name || 'The previous person';
  if (!n && !S.feeds.length && !S.articles.size) return true;
  return askConfirm({ title: `Switch to ${me.name}?`, danger: true, confirmLabel: `Switch to ${me.name}`, cancelLabel: 'Sign out',
    body: (n ? `${n.toLocaleString()} change${n === 1 ? ` by ${who} hasn't` : `s by ${who} haven't`} reached Home Assistant and will be lost. ` : `${who}'s feeds and stars are safe in Home Assistant. `)
      + `What's read, listening positions and downloaded articles on this phone will be removed.` });
}
function forgetLocal() {
  AC.applying = true; S.feeds = []; saveFeeds(); AC.applying = false;
  PAIR.cache.clear(); PAIR.cands.clear(); PAIR.run++;
  S.articles.clear(); invalidateDups(); DB.clear(); S.selectedId = null; S.view = { type: 'all' };
  ['feedme.gone', 'feedme.stars', 'feedme.place', 'feedme.podmarks', SYNC_OUT, SYNC_LOG].forEach(k => localStorage.removeItem(k));
  podMarks = null; STAR_HOLLOW.clear();
}
async function loadStarter() {
  try { const { value } = await haCall({ type: 'frontend/get_system_data', key: SYNC_KEY }); AC.starter = value?.starter?.length ? value : null; }
  catch { AC.starter = null; }
}
async function offerStarter() {
  const value = { starter: S.feeds.map(({ url, title, folder, siteUrl }) => ({ url, title, folder: folder || '', siteUrl: siteUrl || '' })), by: AC.user?.name || '', at: Date.now() };
  await haCall({ type: 'frontend/set_system_data', key: SYNC_KEY, value });
  AC.starter = value;
}
// --- starred articles, full text and all: STAR_N bucket keys (#58) ---
// A star goes to bucket hash(id) mod STAR_N, user data key feed_me.s.<00..1f>, whose value is
// { v: 2, n, z }: z is base64 of the gzipped JSON of its records ({ id: { on, at, a: snapshot } }), n its stars.
// The profile's `chunks` maps each bucket to { h, n, b }: h hashes its records' ids and times (a snapshot never
// changes without its time), n counts its stars, b its bytes. So a sync:
//  - fetches only the buckets whose h differs from this device's own records (or holding a star it lacks);
//  - merges each by time, as before (newest wins; unstars stay 90 days), applies it, and writes it back only if it
//    changed: one message per bucket, each checked against STAR_MAX, the buckets first and the profile, with its index,
//    last, all in the one pass (HA rewrites the whole user file on each write; syncSoon gathers changes first).
// No index (a v1 profile, or one a build from before #66 rewrote without it): every bucket is read; their names are fixed.
// 32 buckets: 2,000 full-text stars are about 12 MB, so about 400 KB each, and room for eight times that.
const STAR_N = 32, STAR_MAX = 3 * 1048576; // bytes in one message to HA (its cap is 4 MiB, the whole message)
const STORED_WARN = 10e6; // Settings warns past this much in HA (docs/ha-sharing-design.md §1.4)
const STAR_KEYS = Array.from({ length: STAR_N }, (_, i) => 's.' + i.toString(16).padStart(2, '0'));
const starBucket = id => STAR_KEYS[parseInt(fnv(id, 0x811c9dc5), 36) % STAR_N];
const starHash = recs => hash(JSON.stringify(Object.keys(recs).sort().map(id => [id, recs[id].on, recs[id].at])));
const starsOn = recs => Object.values(recs).filter(s => s.on).length;
// A star this device doesn't have the article for makes its bucket be read again (the articles were lost, say);
// unless the bucket was read and had no snapshot for it either.
const STAR_HOLLOW = new Set();
const utf8Len = s => new TextEncoder().encode(s).length;
const inChunks = c => isObj(c) ? Object.fromEntries(STAR_KEYS.filter(k => isObj(c[k]) && typeof c[k].h === 'string')
  .map(k => [k, { h: c[k].h, n: Number.isInteger(c[k].n) && c[k].n >= 0 ? c[k].n : 0, b: Number.isInteger(c[k].b) && c[k].b >= 0 ? c[k].b : 0 }])) : null;
async function gzip64(str) {
  const buf = new Uint8Array(await new Response(new Blob([str]).stream().pipeThrough(new CompressionStream('gzip'))).arrayBuffer());
  let bin = ''; for (let i = 0; i < buf.length; i += 0x8000) bin += String.fromCharCode.apply(null, buf.subarray(i, i + 0x8000));
  return btoa(bin);
}
async function gunzip64(b64) {
  const bin = atob(b64), buf = new Uint8Array(bin.length);
  for (let i = 0; i < bin.length; i++) buf[i] = bin.charCodeAt(i);
  return new Response(new Blob([buf]).stream().pipeThrough(new DecompressionStream('gzip'))).text();
}
// A bucket's value as one message, under STAR_MAX: if it doesn't fit (one enormous article), the biggest stars keep
// their title, link and summary but not their full text, until it does.
async function starPack(key, recs) {
  const msg = v => ({ type: 'frontend/set_user_data', key: `${SYNC_KEY}.${key}`, value: v, id: 1e6 });
  for (;;) {
    const value = { v: 2, n: starsOn(recs), z: await gzip64(JSON.stringify(recs)) };
    if (utf8Len(JSON.stringify(msg(value))) <= STAR_MAX) return value;
    const big = Object.entries(recs).filter(([, s]) => s.a && (s.a.html || s.a.full)).sort(([, x], [, y]) => (y.a.html?.length || 0) + (y.a.full?.length || 0) - (x.a.html?.length || 0) - (x.a.full?.length || 0))[0];
    if (!big) throw new Error('Too much to save in Home Assistant');
    const [id, s] = big; console.warn(`Feed Me sync: ${id} is too big for Home Assistant; keeping its summary only`);
    const { html, full, ...rest } = s.a; recs = { ...recs, [id]: { ...s, a: rest } };
  }
}
// the records in a bucket's value; null if it can't be read (left alone, not overwritten)
async function starUnpack(value) {
  if (value == null) return {};
  try { return inStars(JSON.parse(await gunzip64(value.z))); }
  catch (e) { console.warn('Feed Me sync: a star bucket could not be read', e); return null; }
}
// The stars: this device's records, the inbox (inline stars from older builds) and the buckets, merged by time.
// Returns the profile's new index; writes the buckets that changed and this device's records (feedme.stars).
async function syncStars(r) {
  const now = Date.now(), idx = inChunks(r?.chunks), mine = {}, local = inStars(lsGet('feedme.stars', {}));
  for (const a of S.articles.values()) if (a.starred && !local[a.id]) local[a.id] = { on: 1, at: 1 }; // starred before accounts
  for (const [id, s] of Object.entries(inStars(r?.stars))) local[id] = newer(local[id], s); // the inbox
  const by = new Map(STAR_KEYS.map(k => [k, {}]));
  for (const [id, s] of Object.entries(local)) if (s.on || now - s.at < 90 * 864e5) by.get(starBucket(id))[id] = s;
  const out = {}, want = [];
  for (const [k, L] of by) {
    const n = Object.keys(L).length;
    if (idx && (idx[k] ? idx[k].h === starHash(L) && !Object.entries(L).some(([id, s]) => s.on && !S.articles.has(id) && !STAR_HOLLOW.has(id)) : !n)) {
      if (idx[k]) out[k] = idx[k];
      Object.assign(mine, L);
    } else want.push(k);
  }
  // the reads in parallel (also of a bucket the index doesn't list: a pass cut short may have written it); the merges
  // and writes one at a time
  const got = await Promise.all(want.map(k => haCall({ type: 'frontend/get_user_data', key: `${SYNC_KEY}.${k}` }).then(x => x.value)));
  let wrote = 0;
  for (const [i, k] of want.entries()) {
    const L = by.get(k), R = await starUnpack(got[i]);
    if (!R) { if (idx?.[k]) out[k] = idx[k]; Object.assign(mine, L); continue; }
    const M = {};
    for (const id of new Set([...Object.keys(L), ...Object.keys(R)])) {
      let s = newer(L[id], R[id]);
      if (!s.on && now - s.at >= 90 * 864e5) continue;
      if (s !== R[id]) { // this device's record (or the inbox's) won: it carries the article as this device has it
        const a = S.articles.get(id), snap = a ? starSnap(a) : s.a || R[id]?.a;
        s = s.on ? { ...s, ...(snap ? { a: snap } : {}) } : { on: 0, at: s.at };
      }
      M[id] = s;
    }
    applyStars(M);
    for (const [id, s] of Object.entries(M)) if (s.on && !S.articles.has(id)) STAR_HOLLOW.add(id); // no snapshot to show: not re-read every sync
    if (!Object.keys(M).length) { if (got[i] != null) { await haCall({ type: 'frontend/set_user_data', key: `${SYNC_KEY}.${k}`, value: null }); wrote++; } continue; }
    if (got[i] != null && syncCanon(M) === syncCanon(R)) out[k] = { h: starHash(M), n: starsOn(M), b: utf8Len(JSON.stringify(got[i])) };
    else {
      const value = await starPack(k, M);
      await haCall({ type: 'frontend/set_user_data', key: `${SYNC_KEY}.${k}`, value }); wrote++;
      out[k] = { h: starHash(M), n: value.n, b: utf8Len(JSON.stringify(value)) };
    }
    for (const [id, s] of Object.entries(M)) mine[id] = { on: s.on, at: s.at };
  }
  lsSet('feedme.stars', Object.fromEntries(Object.entries(mine).map(([id, s]) => [id, { on: s.on, at: s.at }])));
  AC.wrote = wrote;
  return out;
}
// a debug line (Safari's Web Inspector) with the profile's size, as HA's 4 MiB message cap counts it, and the stars'
// (#58); AC.stored and AC.stars feed Settings' "Stars: 1,240 · 8.2 MB in Home Assistant"
function syncSize(doc, v) {
  AC.size = utf8Len(doc);
  const c = Object.values(v.chunks || {}), sb = c.reduce((t, x) => t + x.b, 0);
  AC.stars = c.reduce((t, x) => t + x.n, 0); AC.stored = AC.size + sb;
  console.info(`Feed Me sync: profile ${(AC.size / 1024).toFixed(1)} KB, stars ${(sb / 1048576).toFixed(2)} MB in ${c.length} keys (${AC.wrote || 0} written), ${v.feeds.length} feeds, ${AC.stars} stars, v${v.v}${AC.newer ? ` (from a newer Feed Me; this build knows v${SYNC_V})` : ''}`);
}
// The profile, last (after the buckets its index points at). Over STAR_MAX it's refused here with a clear error, not
// sent for HA to drop the connection.
async function pushSync(v) {
  const value = { ...v, at: Date.now() }, n = utf8Len(JSON.stringify({ type: 'frontend/set_user_data', key: SYNC_KEY, value, id: 1e6 }));
  if (n > STAR_MAX) throw new Error(`Your profile is too big for Home Assistant (${(n / 1048576).toFixed(1)} MB)`);
  return haCall({ type: 'frontend/set_user_data', key: SYNC_KEY, value });
}

// --- sync that keeps going: the outbox, retries, and what Settings shows (#59) ---
// Sync is home-network only: away from home nothing fails, changes wait. Sync merges whole states by time, so what
// waits isn't a list of operations but which things changed here since the last sync that reached Home Assistant:
// the outbox, feedme.syncOut { 'f:<feed id>' | 's:<article id>': when }. It outlives a relaunch, Settings counts it,
// and a sync that gets through takes out what it carried (a change made during it stays for the next).
// feedme.syncLog { ok, err, errAt, since }: when a sync last got through, the last error and when, and since when
// this device has been syncing (for the overdue line, before the first success).
// A failed sync is tried again on its own: 5 s, 10 s, 20 s… up to 5 minutes apart (retrier, as the Home outbox);
// at once when Feed Me comes back on screen or the network changes; and every 15 minutes while it's open, for what
// other devices changed. Going to the background, a sync with something to send holds the app awake (app.keepAlive).
const SYNC_OUT = 'feedme.syncOut', SYNC_LOG = 'feedme.syncLog';
const SYNC_EVERY = 15 * 60e3, SYNC_WARN = [6, 12, 24, 72, 168, 0]; // hours; 0: off
function syncOut(key) { const o = lsGet(SYNC_OUT, {}); o[key] = Date.now(); lsSet(SYNC_OUT, o); }
const syncPending = () => Object.keys(lsGet(SYNC_OUT, {})).length;
function syncSent(t0) { const o = lsGet(SYNC_OUT, {}); for (const k of Object.keys(o)) if (!(o[k] > t0)) delete o[k]; lsSet(SYNC_OUT, o); }
const syncLog = () => { const l = lsGet(SYNC_LOG, {}); return isObj(l) ? l : {}; };
const syncLogSet = patch => lsSet(SYNC_LOG, { ...syncLog(), ...patch });
const syncRetry = retrier(() => sync(), 5e3, 5 * 60e3);
// the welcome sheet on screen holds sync (its pick decides what's theirs); "Decide later" doesn't (G5)
const welcoming = () => !!AC.welcome && !!$('#dlg-welcome')?.open;
// when the last sync got through, if that's longer ago than Settings' threshold (else 0)
function syncOverdue() {
  const h = S.settings.syncWarnH ?? 24;
  if (!h || !AC.auth || !NAUTH || noSync()) return 0;
  const l = syncLog(), from = Math.max(l.ok || 0, l.since || 0);
  return from && Date.now() - from > h * 3600e3 ? from : 0;
}
function renderSyncDue() {
  const el = $('#sync-due'); if (!el) return;
  const ok = syncLog().ok, text = !syncOverdue() ? '' : ok ? `Last synced ${agoSpoken(ok)}` : 'Not synced yet';
  el.hidden = !text;
  if (el.textContent !== text) { el.textContent = text; el.setAttribute('aria-label', text + '. Open Settings'); }
}
// the app holds itself awake (a background task) while a sync started on leaving finishes
function syncKeepAlive(p) {
  if (!nativeHas('keepAlive')) return p;
  native.call('app.keepAlive', { on: true }).catch(() => {});
  return Promise.resolve(p).finally(() => native.call('app.keepAlive', { on: false }).catch(() => {}));
}
// back on screen, or on a network: now, and the retries' waits start over
function syncNudge() {
  if (!AC.auth || noSync()) return;
  syncRetry.ok(); clearTimeout(syncTimer); syncTimer = null; sync();
}
// every minute while on screen: a retry if one's due (in case a timer was lost to a suspension), and a regular look
// for other devices' changes
function syncTick() {
  renderSyncDue();
  if (!AC.auth || noSync() || document.hidden || AC.busy || syncRetry.waiting) return;
  if (Date.now() - Math.max(AC.last, AC.tried) > (syncPending() || AC.err ? 5 * 60e3 : SYNC_EVERY)) sync();
}

async function sync() {
  if (!AC.auth || welcoming() || noSync()) return;
  if (AC.busy) { AC.again = true; return AC.busy; }
  const t0 = AC.tried = Date.now();
  if (!syncLog().since && !syncLog().ok) syncLogSet({ since: t0 }); // the first try on this device
  AC.busy = (async () => {
    try {
      if (!AC.user) { AC.user = await haCall({ type: 'auth/current_user' }); if (AC.user.is_admin) await loadStarter(); }
      const me = { userId: AC.user.id, name: AC.user.name }, acct = lsGet('feedme.acct', {});
      const { value } = await haCall({ type: 'frontend/get_user_data', key: SYNC_KEY });
      // Someone else signed in on this phone (G2, #60): the previous person's things are wiped only now that the new
      // profile has loaded (a failed load leaves them be), and only if they say so; no, and the new person is signed out.
      if (acct.userId && acct.userId !== me.userId) {
        if (!await switchOk(acct, me)) { haSignOut(); toast(`Signed out; ${acct.name || 'the previous person'}'s feeds stay on this phone`); return; }
        forgetLocal(); localStorage.removeItem('feedme.acct'); syncLogSet({ since: t0 }); render(); toast(`Showing ${me.name}'s feeds`);
      }
      // The app started without Home Assistant, on the built-in list: an account that already has feeds replaces it.
      if (NAUTH && value?.v && acct.userId !== me.userId && !customized()) {
        const keep = new Set((Array.isArray(value.feeds) ? value.feeds : []).map(f => f?.id));
        AC.applying = true;
        try { for (const f of [...S.feeds]) if (!keep.has(f.id)) removeFeed(f.id); } finally { AC.applying = false; }
      }
      if (!value?.v) {
        // Nothing in this profile yet: this device's own subscriptions become theirs (the phone in use before accounts),
        // otherwise they pick from the starter list.
        if (acct.userId !== me.userId && !customized()) {
          await loadStarter();
          // nothing here is theirs yet (the built-in list): nothing waits to go
          lsSet(SYNC_OUT, {}); AC.last = Date.now(); AC.err = ''; syncLogSet({ ok: AC.last }); syncRetry.ok();
          if (!AC.welcome) welcomeStarter();
          return;
        }
        lsSet('feedme.acct', me);
        AC.newer = 0;
        const v = mergeSync(null); v.chunks = await syncStars(null); syncSize(syncCanon(v), v);
        await pushSync(v);
        if (AC.user.is_admin && S.feeds.length) { await loadStarter(); if (!AC.starter) await offerStarter().catch(() => {}); }
      } else {
        // a profile from a newer Feed Me: what this build knows merges, the rest is kept (mergeSync), Settings asks for an update
        AC.newer = syncV(value) > SYNC_V ? syncV(value) : 0;
        const v = mergeSync(value), added = applySync(v);
        lsSet('feedme.acct', me);
        v.chunks = await syncStars(value);
        const { at, ...was } = value, doc = syncCanon(v);
        syncSize(doc, v);
        if (doc !== syncCanon(was)) await pushSync(v);
        render();
        if (added.length) refreshAll(added, { quiet: true });
      }
      AC.last = Date.now(); AC.err = '';
      syncSent(t0); syncLogSet({ ok: AC.last }); syncRetry.ok();
    } catch (e) {
      AC.err = e.message; syncLogSet({ err: e.message, errAt: Date.now() });
      // Signed out only when the app says the session is over: it ends it itself when Home Assistant refuses the
      // refresh token (invalid_grant). Anything else, a 403 from a proxy or HA's IP ban, a hiccup, is tried again (G9).
      const st = e.auth && NAUTH ? await nCall('auth.state').catch(() => null) : null;
      if (e.auth && !st?.signedIn) { haSave(null); AC.user = null; toast('Sign in again to keep your feeds with your account', 'Sign in', haLogin); }
      else if (AC.auth) syncRetry.failed();
    } finally {
      AC.busy = null; renderAccount(); renderSyncDue();
      if (AC.again) { AC.again = false; syncSoon(); }
    }
  })();
  return AC.busy;
}
let syncTimer = null;
function syncSoon(ms = 2000) {
  if (!AC.auth || welcoming() || noSync()) return;
  clearTimeout(syncTimer); syncTimer = setTimeout(() => { syncTimer = null; sync(); }, ms);
}

// The first-launch topics away from Home Assistant (#starter-feeds), as a starter list: each topic is a folder, and
// only the topics marked "on" start ticked.
const TOPICS = () => JSON.parse($('#starter-feeds').textContent).flatMap(t => t.feeds.filter(f => !f.extra).map(f => ({ ...f, folder: t.topic, on: !!t.on })));

// A new Home Assistant account (or "Use on this device only") picks from the household's starter list an admin set,
// or from the first-launch topics.
const welcomeStarter = () => AC.starter?.starter ? welcomeOpen(AC.starter.starter) : welcomeOpen(TOPICS(), { topics: true });

// --- first start on an empty profile: pick from the starter feeds, all ticked (or, with topics, the topics marked on) ---
function welcomeOpen(list, { topics = !!list.topics } = {}) {
  AC.welcome = list; list.topics = topics;
  const by = new Map();
  for (const f of list) { const k = f.folder || ''; if (!by.has(k)) by.set(k, []); by.get(k).push(f); }
  const groups = topics ? [...by] : [...by].sort((a, b) => !a[0] - !b[0]);
  $('#w-title').textContent = AC.user?.name ? `Welcome, ${AC.user.name}` : 'Welcome to Feed Me';
  $('#w-intro').textContent = topics
    ? 'Pick a few topics to start with. Feed Me follows the sites, podcasts and video channels in them; you can add your own, or remove any, anytime.'
    : `${AC.starter?.by ? `These are ${AC.starter.by}'s feeds` : 'Here are some feeds to start with'}, all ticked. Untick what you don't want; you can add and remove feeds anytime.`
      + (AC.auth ? ' Your subscriptions and starred articles stay with your Home Assistant account.' : '');
  $('#w-list').classList.toggle('topics', topics);
  $('.wtools', $('#dlg-welcome')).hidden = topics;
  $('#w-add').hidden = !topics;
  // topics fold their feeds away (their names show under the topic); a household list shows small folders open
  const open = fs => !topics && (groups.length === 1 || fs.length <= 4);
  $('#w-list').innerHTML = groups.map(([folder, fs]) => `<div class="wgrp">
      <div class="whead"><label><input type="checkbox" class="wfold"${fs.some(f => f.on !== false) ? ' checked' : ''}><span class="wt"><b>${esc(folder || 'Other')}</b>${topics ? `<small>${esc(fs.map(f => f.title).join(', '))}</small>` : ''}</span></label>
        <button type="button" class="wmore" aria-expanded="${open(fs)}"><span class="wn"></span>${ic('down')}</button></div>
      <div class="pick"${open(fs) ? '' : ' hidden'}>${fs.map(f => `<label><input type="checkbox"${f.on !== false ? ' checked' : ''} data-u="${esc(f.url)}"><span>${esc(f.title || host(f.url))}<small>${esc(host(f.siteUrl || f.url))}</small></span></label>`).join('')}</div></div>`).join('');
  welcomeCount(); labelControls($('#w-list'));
  if (!$('#dlg-welcome').open) $('#dlg-welcome').showModal();
  renderList();
}
function welcomeCount() {
  for (const g of $$('#w-list .wgrp')) {
    const all = $$('input[data-u]', g), on = all.filter(i => i.checked).length, fold = $('.wfold', g);
    fold.checked = on === all.length; fold.indeterminate = on > 0 && on < all.length;
    $('.wn', g).textContent = `${on} of ${all.length}`;
    // the name starts with what it shows ("3 of 3"), for Voice Control and the accessibility audit
    $('.wmore', g).setAttribute('aria-label', `${on} of ${all.length} feeds in ${$('.wt b', g)?.textContent || 'this topic'} ticked`);
  }
  const n = $$('#w-list input[data-u]:checked').length;
  $('#w-go').textContent = n ? `Follow ${n} feed${n === 1 ? '' : 's'}` : 'Start with no feeds';
}
function welcomeDone() {
  const urls = new Set($$('#w-list input[data-u]:checked').map(i => i.dataset.u));
  const pick = (AC.welcome || []).filter(f => urls.has(f.url)), topics = !!AC.welcome?.topics;
  AC.welcome = null; $('#dlg-welcome').close();
  for (const f of pick) if (!S.feeds.some(x => x.url === f.url)) S.feeds.push({ id: hash(f.url), url: f.url, title: f.title || host(f.url), folder: f.folder || '', siteUrl: f.siteUrl || '', error: '' });
  lsPut('feedme.picked', '1');
  if (AC.user) lsSet('feedme.acct', { userId: AC.user.id, name: AC.user.name });
  else if (haHosted()) lsPut('feedme.local', '1'); // Home Assistant's "Use on this device only"
  saveFeeds(); render();
  if (AC.auth) sync();
  const fresh = S.feeds.filter(f => !f.lastFetched);
  if (fresh.length) refreshAll(fresh, { quiet: true });
}

function renderAccount() {
  const el = $('#s-account'); if (!el) return;
  if (!NAUTH) { el.innerHTML = ''; return; }
  renderAppAccount(el);
  labelControls(el);
}
// The app: Home Assistant is optional (address, sign-in, or keep this phone to itself); without it nothing asks for it.
function renderAppAccount(el) {
  const ha = window.native.ha || '', u = AC.user, off = noSync();
  const sect = `<div class="sect">Home Assistant</div>`;
  if (!ha) {
    el.innerHTML = sect + `<div class="sgroup"><div class="setrow"><span>Not connected<br><span class="hint">Optional — sync feeds and stars through your own Home Assistant server.</span></span></div>
      <div class="setrow"><input class="input" id="s-ha-url" type="url" inputmode="url" autocapitalize="off" autocorrect="off" spellcheck="false" placeholder="Your Home Assistant's https:// address" aria-label="Home Assistant address" style="flex:1;min-width:0"><button class="btn primary" data-acct="connect">Connect</button></div></div>`;
  } else {
    el.innerHTML = sect + `<div class="sgroup">` + (AC.auth
      ? `<div class="setrow"><span>${u ? `Signed in as <b>${esc(u.name)}</b>` : 'Signed in'}<br><span class="hint">${off ? 'Not syncing on this phone' : AC.err ? `Couldn't sync: ${esc(AC.err)}` : AC.newer ? 'Update Feed Me to sync everything: a newer version saved this profile. Feeds and stars still sync.' : AC.last ? `Synced ${AC.last > Date.now() - 60e3 ? 'just now' : ago(AC.last) + ' ago'}` : 'Syncing…'}</span></span><button class="btn" data-acct="signout">Sign out</button></div>`
        + (off ? '' : syncStatusRows())
        + (AC.stored && !off ? `<div class="setrow"><span>Stars: ${AC.stars.toLocaleString()} · ${AC.stored < 1e6 ? Math.max(1, Math.round(AC.stored / 1e3)) + ' KB' : (AC.stored / 1e6).toFixed(1) + ' MB'} in Home Assistant${AC.stored > STORED_WARN ? `<br><span class="hint" style="color:var(--text)">Over ${STORED_WARN / 1e6} MB, Home Assistant slows down: it rewrites all of it on every save, and every backup carries it. Unstarring articles you no longer need makes it smaller.</span>` : ''}</span></div>` : '')
        + (u?.is_admin ? `<div class="setrow"><span>Starter feeds for new accounts<br><span class="hint">${AC.starter ? `${AC.starter.starter.length} feeds from ${esc(AC.starter.by || 'an admin')}` : 'Not set (using built-in list)'}</span></span><button class="btn" data-acct="starter">Use my ${S.feeds.length}</button></div>` : '')
      : `<div class="setrow"><span>Not signed in<br><span class="hint">Sign in with Home Assistant to sync feeds and stars across devices.</span></span><button class="btn primary" data-acct="signin">Sign in</button></div>`)
      + (AC.auth ? `<div class="setrow"><label for="s-share-alert">Alert people I send articles to<br><span class="hint">A Home Assistant notification on their phone, when it has the Home Assistant app.</span></label><input type="checkbox" id="s-share-alert" data-acct="sharealert"${S.settings.shareAlert !== false ? ' checked' : ''}></div>` : '')
      + `<div class="setrow"><label for="s-ha-nosync">Don't sync on this phone<br><span class="hint">Subscriptions and stars stay on this phone only.</span></label><input type="checkbox" id="s-ha-nosync" data-acct="nosync"${off ? ' checked' : ''}></div>`
      + `<div class="setrow"><span>${esc(ha)}</span>${window.native.ha ? `<button class="btn" data-acct="disconnect">Disconnect</button>` : ''}</div></div>`;
  }
  $('#s-local').textContent = AC.auth && !off ? 'Subscriptions and starred articles are kept in your Home Assistant profile; everything else stays on this device.' : 'Everything is stored on this device only.';
}
// Settings' sync rows (#59): when a sync last got through, what waits, the last error and when, Sync now, and when
// the quiet "Last synced …" line under the feeds starts showing.
function syncStatusRows() {
  const l = syncLog(), n = syncPending(), hours = S.settings.syncWarnH ?? 24;
  const lines = [
    `Last synced: ${l.ok ? agoSpoken(l.ok) : 'not yet'}`,
    n ? `${n.toLocaleString()} change${n === 1 ? '' : 's'} waiting to sync` : 'Nothing waiting to sync',
    ...(l.err ? [`Last error, ${agoSpoken(l.errAt || 0)}: ${esc(l.err)}`] : []),
  ];
  const label = h => !h ? 'Never' : h < 48 ? `${h} hours` : `${h / 24} days`;
  return `<div class="setrow"><span>Sync<br><span class="hint" id="s-sync-status">${lines.join('<br>')}</span></span><button class="btn" data-acct="syncnow"${AC.busy ? ' disabled' : ''}>${AC.busy ? 'Syncing…' : 'Sync now'}</button></div>`
    + `<div class="setrow"><label for="s-sync-warn">Warn when not synced for<br><span class="hint">A quiet line under your feeds. Sync works on your home network; changes made away wait on this phone.</span></label><select class="input" id="s-sync-warn">${SYNC_WARN.map(h => `<option value="${h}"${h === hours ? ' selected' : ''}>${label(h)}</option>`).join('')}</select></div>`;
}
// HTTPS only (G12): plain http would carry the sign-in across the network unencrypted. Plain http to this device
// itself (loopback) is for the development mocks, in Debug builds only (native.debug); Auth.swift's normalize agrees.
const HA_HTTPS = 'Home Assistant needs an https:// address: plain http would send your sign-in across the network unencrypted.';
function haAddressOk(raw) {
  const m = /^([a-z][a-z0-9+.-]*):\/\//i.exec(raw);
  if (!m || m[1].toLowerCase() === 'https') return true; // no scheme: the app adds https://
  if (m[1].toLowerCase() !== 'http' || !window.native?.debug) return false;
  try { return /^(127(\.\d{1,3}){3}|localhost|\[::1\])$/.test(new URL(raw).hostname); } catch { return false; }
}
function haSignOut() {
  haSave(null); wsReset(); AC.user = null; AC.last = 0; AC.newer = 0; AC.stored = 0; lsPut('feedme.signedout', '1');
  clearTimeout(syncTimer); syncTimer = null; syncRetry.ok();
  if (NAUTH) nCall('auth.signOut').catch(() => {});
}
async function accountAction(act) {
  if (act === 'signin') return haLogin();
  if (act === 'syncnow') {
    syncNudge(); renderAccount();
    await AC.busy; return renderAccount();
  }
  if (act === 'syncwarn') { S.settings.syncWarnH = +$('#s-sync-warn').value; saveSettings(); return renderSyncDue(); }
  if (act === 'connect') {
    if (!$('#s-ha-url').value.trim()) { $('#s-ha-url').focus(); return toast('Type your Home Assistant address, e.g. https://homeassistant.local'); }
    if (!haAddressOk($('#s-ha-url').value.trim())) { $('#s-ha-url').focus(); return toast(HA_HTTPS); }
    const b = $('#s-account [data-acct="connect"]'); b.disabled = true; b.textContent = 'Connecting…';
    try { flush(); savePlace(); await nCall('ha.set', { url: $('#s-ha-url').value }); } // the app reloads the page as it answers
    catch (e) { toast(e.message); renderAccount(); }
    return;
  }
  if (act === 'disconnect') {
    if (!await askConfirm({ title: 'Disconnect Home Assistant?', body: 'Your feeds stay on this phone, and stay in your Home Assistant profile.', confirmLabel: 'Disconnect', danger: true })) return;
    flush(); savePlace(); AC.auth = null;
    return nCall('ha.set', { url: null }).catch(e => toast(e.message));
  }
  if (act === 'sharealert') { S.settings.shareAlert = $('#s-share-alert').checked; saveSettings(); return; }
  if (act === 'nosync') {
    if ($('#s-ha-nosync').checked) lsPut('feedme.local', '1');
    else { localStorage.removeItem('feedme.local'); syncLogSet({ since: Date.now() }); syncNudge(); }
    return renderAccount();
  }
  if (act === 'signout') {
    if (!await askConfirm({ title: 'Sign out of Feed Me?', body: 'Your feeds stay on this device, and stay in your Home Assistant profile.', confirmLabel: 'Sign out', danger: true })) return;
    // What waits goes to this person's profile first (G2, #60): signed out, it can't, and if someone else signs in next
    // it would be lost. Not sent (away from home), it stays in the outbox for their next sign-in here.
    if (syncPending() && !noSync()) {
      const b = $('#s-account [data-acct="signout"]'); if (b) { b.disabled = true; b.textContent = 'Syncing…'; }
      clearTimeout(syncTimer); syncTimer = null;
      while (AC.busy) await AC.busy;
      await sync();
    }
    haSignOut();
    const n = !noSync() && syncPending();
    if (n) toast(`${n.toLocaleString()} change${n === 1 ? '' : 's'} couldn't reach Home Assistant; ${n === 1 ? 'it syncs' : 'they sync'} when you sign in again`);
    return renderAccount();
  }
  if (act === 'starter') {
    if (!await askConfirm({ title: 'Set starter feeds?', body: `New accounts will start with your ${S.feeds.length} feeds ticked.`, confirmLabel: 'Set starter feeds' })) return;
    try { await offerStarter(); toast('New accounts start with your feeds'); } catch (e) { toast(e.message); }
    renderAccount();
  }
}

/* ---------- the iPhone app: Siri, Shortcuts, widgets, the share sheet ---------- */
// The app hands the page things to do (native.on('intent')): Siri and Shortcuts (Open List, Add Feed), feedme:// links
// from the widgets and other apps, links shared with "Add to Feed Me", and an episode Siri or the widget started
// playing. In return the page tells the app what its widgets show (widget.snapshot). Nothing here runs elsewhere.
const APP_INTENTS = !!window.native?.caps?.includes('intents');
const intentAdds = []; // one Add dialog at a time
function appIntent(x) {
  if (x.action === 'toast' && x.message) { toast(x.message); return; }
  if (x.action === 'import' && x.text) {
    $$('dialog[open]').forEach(d => { if (d.id !== 'dlg-welcome') d.close(); });
    handleOpmlText(x.text);
    return;
  }
  if (x.action === 'add') { intentAdds.push(x); if (intentAdds.length === 1) nextIntentAdd(); return; }
  if (x.action === 'play') { // an episode Siri or the widget started: show it (the app ignores it until the page loads it)
    if (P.id === x.id) return;
    const e = x.episode;
    if (!S.articles.get(x.id)?.audio && e?.url) // its article is gone (removed feed, pruned): show it from what the app knows
      S.articles.set(x.id, { id: x.id, feedId: null, title: e.title, author: e.show, audio: e.url, image: e.art, pos: e.position || 0, dur: e.duration || 0, date: Date.now(), read: true, starred: false, added: Date.now(), lastSeen: Date.now() });
    if (S.articles.get(x.id)?.audio) playEpisode(x.id, { autoplay: false });
    return;
  }
  // (not the first-launch topics: they wait for a choice; non-auto Add dialogs yield to Open intents)
  $$('dialog[open]').forEach(d => { if (d.id !== 'dlg-welcome' && (d.id !== 'dlg-add' || !intentAdds[0]?.go)) d.close(); });
  if (x.action === 'open') {
    closeReader();
    // Unread and All Articles are the two sides of the Unread only switch: they set it as a tap would, and it stays.
    // The other lists keep the switch as the person left it.
    if (x.view === 'unread' || x.view === 'all') { setView({ type: 'all' }); const f = x.view === 'unread' ? 'unread' : 'all'; if (S.settings.filter !== f) setFilter(f); }
    else if (x.view === 'shows') { if (counts().hasShows) setView({ type: 'shows' }); else { setView({ type: 'all' }); toast('No podcast or video shows yet'); } }
    else if (x.view === 'podcasts' || x.view === 'audio') setView({ type: 'audio' });
    else if (x.view === 'video') setView({ type: 'video' });
    else if (x.view === 'articles') setView({ type: 'articles' });
    else setView({ type: x.view });
  } else if (x.action === 'article') {
    const a = S.articles.get(x.id);
    if (!a) return toast("That article isn't here any more");
    if (!S.list.includes(a.id)) setView(S.feedMap.has(a.feedId) ? { type: 'feed', id: a.feedId } : { type: 'all' });
    selectArticle(a.id);
  } else if (x.action === 'home') { // feedme://home[/<event key>], a share's notification: that item in Home
    let key = typeof x.key === 'string' ? x.key : '';
    if (key.includes('%')) try { key = decodeURIComponent(key); } catch {}
    openHomeItem(key);
  } else if (x.action === 'feed') { // feedme://feed/<id>, from the Listening widget's shows: as the drawer opens it
    if (x.id === HOME.id) return openHomeItem(''); // Home is built in (and the link in an older build's notifications)
    if (!S.feedMap.has(x.id)) return toast("You don't follow that show any more");
    closeReader();
    setView({ type: 'feed', id: x.id });
  }
}
function nextIntentAdd() {
  const x = intentAdds[0], d = $('#dlg-add');
  if (!x) return;
  if (d.open) d.close();
  const isSearch = !!(x.isSearch || (x.go && x.url && !looksLikeUrl(x.url)));
  openAdd(x.url || '', { folder: x.folder || '', search: isSearch });
  d.addEventListener('close', () => { intentAdds.shift(); setTimeout(nextIntentAdd, 300); }, { once: true });
  if (x.go && x.url && !isSearch) $('#add-form').requestSubmit($('#add-go')); // from Siri or the share sheet: find the feed now
}
let snapTimer = 0, snapLast = '';
function widgetSnapshot() {
  if (!APP_INTENTS || !S.ready) return;
  clearTimeout(snapTimer);
  snapTimer = setTimeout(sendSnapshot, 1000);
}
function sendSnapshot() {
  snapTimer = 0;
  const c = counts(), arts = [...S.articles.values()].filter(a => S.feedMap.has(a.feedId)).sort((a, b) => (b.date || 0) - (a.date || 0));
  const episode = ep => { if (!ep) return null; const f = S.feedMap.get(ep.feedId), art = ep.image || f?.image;
    return { id: ep.id, title: ep.title || '', show: f?.title || '', url: epUrl(ep.audio), art: art ? epUrl(art) : null, position: ep.pos || 0, duration: ep.dur || 0 }; };
  const manualIds = typeof HUBS !== 'undefined' ? HUBS.loadQueue().audioManual : [];
  const manualEps = manualIds.map(id => S.articles.get(id)).filter(a => a && a.audio && !a.done && S.feedMap.has(a.feedId));
  const walkEps = typeof walkQueueEpisodes === 'function' ? walkQueueEpisodes({ type: 'all' }, { ignoreFilters: true }).filter(a => a && a.audio && !a.done && S.feedMap.has(a.feedId)) : [];
  const fallbackEps = arts.filter(a => a.audio && !a.done);
  const pickedEps = [], seenEp = new Set();
  for (const a of [...manualEps, ...walkEps, ...fallbackEps]) {
    if (seenEp.has(a.id)) continue;
    seenEp.add(a.id); pickedEps.push(a);
    if (pickedEps.length >= 2) break;
  }
  const [ep1, ep2] = pickedEps;
  const folders = [...new Set(S.feeds.map(f => (f.folder || '').trim()).filter(Boolean))].sort((a, b) => a.localeCompare(b));
  const feedUrls = [...new Set(S.feeds.map(f => f.url).filter(Boolean))];
  const snap = { unread: c.total, starred: c.starred, rate: speedForFeed(ep1?.feedId),
    headlines: arts.filter(a => !a.read).slice(0, 6).map(a => ({ id: a.id, title: a.title || '', source: S.feedMap.get(a.feedId)?.title || '', date: a.date || 0 })),
    latest: episode(ep1), next: episode(ep2), shows: widgetShows(c.byFeed), folders, feedUrls };
  const j = JSON.stringify(snap);
  if (j === snapLast) return;
  snapLast = j;
  native.call('widget.snapshot', snap).catch(() => { snapLast = ''; });
}
// Shared artwork & ordering helpers for the Shows view and the Listening widget:
// `art` is the feed's own picture, else the one most of its episodes carry (the show's artwork; for a channel,
// the newest video's), else the site icon the app saved.
function showArt(f, p) {
  if (!f) return '';
  if (f.image) return epUrl(f.image);
  let artMap = p?.arts;
  if (!artMap) {
    artMap = new Map();
    for (const a of S.articles.values()) {
      if (a.feedId === f.id && a.image && (a.audio || a.video)) {
        const e = artMap.get(a.image) || { n: 0, d: 0 };
        e.n++; e.d = Math.max(e.d, a.date || 0); artMap.set(a.image, e);
      }
    }
  }
  const common = [...artMap].sort((x, y) => y[1].n - x[1].n || y[1].d - x[1].d)[0]?.[0];
  const h = host(f.siteUrl || f.url || '');
  const u = common || (h && !noIconHost(h) && iconCache()[h]?.u) || '';
  return u ? epUrl(u) : '';
}
function showList(byFeed = counts().byFeed, { limit = 0, kind = 'all' } = {}) {
  const per = feedMedia(), out = [];
  for (const f of S.feeds) {
    const p = per.get(f.id), video = isYtFeed(f);
    if (!video && !isPodFeed(f)) continue;
    const k = video ? 'video' : 'podcast';
    if (kind !== 'all' && k !== kind) continue;
    const h = host(f.siteUrl || f.url || ''), art = showArt(f, p);
    out.push({ id: f.id, title: f.title || h, kind: k, unread: byFeed.get(f.id) || 0,
      art: art || null, priority: !!f.priority, last: p?.last || 0 });
  }
  out.sort((a, b) => b.priority - a.priority || b.unread - a.unread || b.last - a.last);
  return (limit ? out.slice(0, limit) : out).map(({ last, ...s }) => s);
}
// The Listening widget's grid (after two hours without playback): up to 12 shows, priority first, then freshest timely unread episode, then unread count.
function timelyShowScore(f, unread, bestByFeed) {
  const best = bestByFeed?.get(f.id) || 0;
  return (f.priority ? 1e6 : 0) + best * 1000 + Math.min(999, unread || 0);
}
const widgetShows = byFeed => {
  const bestByFeed = new Map();
  if (typeof timelyScore === 'function') {
    const now = Date.now();
    for (const a of S.articles.values()) {
      if (a.read || a.done || (!a.audio && !a.video)) continue;
      const sc = timelyScore(a, now);
      if (sc > (bestByFeed.get(a.feedId) || 0)) bestByFeed.set(a.feedId, sc);
    }
  }
  const list = showList(byFeed);
  list.sort((a, b) => timelyShowScore(b, b.unread, bestByFeed) - timelyShowScore(a, a.unread, bestByFeed));
  return list.slice(0, 12);
};
function intentsInit() {
  if (!APP_INTENTS) return;
  window.native.on('intent', appIntent);
  native.call('intents.ready').then(list => list.forEach(appIntent)).catch(() => {});
  widgetSnapshot();
}

/* ---------- boot ---------- */
// Three version numbers, each for something different:
//  - feedme.schema (localStorage): how far this device's stored data (localStorage and the articles in IndexedDB) has
//    been brought up to date: the number of MIGRATIONS that have run. Each runs once, in order, at start-up (migrate,
//    from init, once the feeds and articles are loaded). A new one goes at the end; none is removed or reordered,
//    since a device can skip any number of builds. Not migrations: an article stored before keys (k undefined) is
//    keyed when its feed lists it again (mergeItems: the key comes from the feed's guid, which isn't stored), and
//    showFull is reset on every start (it's per visit).
//  - the sync profile's v (SYNC_V, #66/#69): the shape of the profile in Home Assistant, which every device and
//    build shares, so it can't be migrated in one place: each build merges what it knows and keeps what it doesn't.
//  - SANITIZE_V (#74): the version of sanitize(). A bump cleans every stored article again, in the background
//    (resanitizeStored; feedme.sanitizeV is the version they were last cleaned by).
const MIGRATIONS = [
  // 1: YouTube Shorts stored before they were filtered out
  () => {
    const shorts = [...S.articles.values()].filter(isShort).map(a => a.id);
    shorts.forEach(id => S.articles.delete(id));
    if (shorts.length) DB.write([], shorts);
  },
  // 2: duplicates stored before keys (dedupeStored); 'feedme.dedup' was its own flag before feedme.schema
  () => { if (localStorage.getItem('feedme.dedup') !== '1') dedupeStored(); localStorage.removeItem('feedme.dedup'); },
  // 3: feeds saved before each field had its own time (G10): folder, pair, priority and the rest date from at
  () => {
    for (const f of S.feeds) { f.fat ??= f.at || 0; f.pat ??= f.at || 0; f.prat ??= 0; f.ft ??= ftOf(f); }
    lsSet('feedme.feeds', S.feeds);
  },
];
function migrate() {
  for (let n = lsGet('feedme.schema', 0); n < MIGRATIONS.length; n++) {
    try { MIGRATIONS[n](); } catch (e) { console.warn('Feed Me: migration', n + 1, 'failed', e); return; } // again next start
    lsSet('feedme.schema', n + 1);
  }
}
// The one visibilitychange listener (from init, once the player is set up), in this order.
// Leaving the screen (iOS may suspend the page any moment after):
//  1. the episode's and the video's positions, then every unsaved article to IndexedDB (flush, #41), and the list's
//     place
//  2. sync changes made just before leaving now, the app held awake for it (#59)
//  3. what the widgets show (their timer would stop in the background)
// Coming back:
//  1. a refresh, if the last one is older than the auto-refresh interval (at most 5 minutes)
//  2. sync: send what waits, and pick up what other devices changed (#59)
//  3. Home's own refresh (#67; skipped while the refresh in 1 runs, which does Home too), and the "last synced" line
function onVisibility() {
  if (document.hidden) {
    savePos(); ytSavePos(S.articles.get(S.selectedId), true); flush(); savePlace();
    if (AC.auth && !noSync() && (syncTimer || syncPending())) { clearTimeout(syncTimer); syncTimer = null; syncKeepAlive(sync()); }
    if (snapTimer) { clearTimeout(snapTimer); sendSnapshot(); }
  } else {
    const m = +S.settings.refreshMins;
    if (m && Date.now() - S.lastRefresh > Math.min(m, 5) * 60e3) refreshAll(S.feeds, { quiet: true });
    if (AC.auth && (syncPending() || AC.err || Date.now() - AC.last > 60e3)) syncNudge();
    homeTick(); renderSyncDue();
  }
}
async function init() {
  loadSettings(); applyTheme();
  if (NAUTH) await haNativeLoad();
  await DB.open();
  for (const a of await DB.all()) { delete a.showFull; S.articles.set(a.id, a); } // showFull: per visit, not stored
  resanitizePlan();
  try { S.feeds = JSON.parse(localStorage.getItem('feedme.feeds') || 'null'); } catch { S.feeds = null; }
  if (window.native?.caps?.includes('auth') && localStorage.getItem('feedme.feeds') === null) lsPut('feedme.offerOld', '1'); // a new install
  // On Home Assistant a new device waits for the person's account (or their pick from the starter list); anywhere
  // else the first-launch topics show until this device has picked (or chosen to start empty) once: feedme.picked,
  // not just an empty list, since one gets saved without a choice (connecting Home Assistant, then disconnecting).
  // A device that already has feeds has chosen.
  if (!Array.isArray(S.feeds)) S.feeds = [];
  if (S.feeds.length) lsPut('feedme.picked', '1');
  const firstPick = !haHosted() && !localStorage.getItem('feedme.picked');
  saveFeeds();
  migrate();
  if (S.view.type === 'feed' && !S.feedMap.has(S.view.id)) S.view = { type: 'all' };
  if (S.view.type === 'folder' && !S.feeds.some(f => f.folder === S.view.name)) S.view = { type: 'all' };
  if (['shows', 'audio', 'podcasts', 'video', 'articles'].includes(S.view.type)) {
    S.mode = S.settings.mode = S.view.type === 'shows' ? (counts().hasAudio ? 'audio' : 'video')
      : S.view.type === 'podcasts' ? 'audio' : S.view.type;
    S.view = { type: 'all' };
  }
  bind(); playerInit();
  if (DB.failed) toast("Articles can't be saved on this device right now: they'll be fetched again next time");
  const place = loadPlace();
  render();
  if (place) { if (!restoreAnchor(place.anchors || [])) $('#list').scrollTop = place.top || 0; }
  if (firstPick) welcomeOpen(TOPICS(), { topics: true });
  S.ready = true;
  syncRemoteNext();
  syncNativeAudioQueue();
  S.lastRefresh = Math.max(0, ...S.feeds.map(f => f.lastFetched || 0));
  scheduleAuto();
  // refresh on every launch unless we just did; failed or never-fetched feeds always get another try
  if (S.feeds.some(f => !f.lastFetched || f.error) || Date.now() - S.lastRefresh > 60e3) refreshAll(S.feeds, { quiet: true });
  else homeTick();
  setInterval(() => { homeTick(); syncTick(); }, 60e3);
  if (RESAN.todo) setTimeout(resanitizeStored, 1500); // in the background, once the page is up
  if (AC.auth) { sync(); renderList(); }
  renderSyncDue();
  document.addEventListener('visibilitychange', onVisibility);
  // the network came back or changed (Wi-Fi at home): what waits goes now
  const netBack = () => { syncNudge(); homeFlush(); };
  addEventListener('online', netBack);
  window.native?.on?.('net', x => { if (x?.online) netBack(); }); // the app's network path monitor
  $('#sync-due').addEventListener('click', () => $('#btn-settings').click());
}
// a failed startup shows an error screen with a Reload button, not a blank page
init().then(intentsInit, showFatal);

// Feed Me service worker: keeps the app shell available offline.
// Feeds themselves are stored in IndexedDB by the page, so they don't need caching here.
const VERSION = 'dev'; // replaced by deploy-ha.sh
const CACHE = 'feedme-shell-' + VERSION;
const SHELL = ['./index.html', './manifest.webmanifest', './icon.svg', './icon-192.png', './icon-512.png', './icon-180.png'];

self.addEventListener('install', e => {
  e.waitUntil(caches.open(CACHE).then(c => Promise.all(SHELL.map(u => c.add(new Request(u, { cache: 'reload' })).catch(() => {})))).then(() => self.skipWaiting()));
});
self.addEventListener('activate', e => {
  e.waitUntil(caches.keys().then(ks => Promise.all(ks.filter(k => k !== CACHE).map(k => caches.delete(k)))).then(() => self.clients.claim()));
});
// Network-first for our own files (so updates land immediately), cache fallback when offline.
// HA serves /local/ with Cache-Control max-age=31 days, so every network fetch must revalidate
// ({cache:'no-cache'}) or the browser's HTTP cache keeps handing back the old app.
// Home Assistant's /local/ answers 403 for a bare folder URL, so any page load goes to index.html.
self.addEventListener('fetch', e => {
  const req = e.request;
  const url = new URL(req.url);
  // feeds, and Home Assistant's own API and sign-in (the TV), go straight to the network
  if (req.method !== 'GET' || url.origin !== location.origin || url.pathname.includes('/proxy/') || /^\/(api|auth)\//.test(url.pathname)) return;
  const page = new URL('./index.html', self.registration.scope).href;
  const nav = req.mode === 'navigate';
  const target = nav ? page : req;
  e.respondWith(
    fetch(target, { cache: 'no-cache' }).then(res => {
      if (res.ok) { const copy = res.clone(); caches.open(CACHE).then(c => c.put(target, copy)); return res; }
      return nav ? caches.match(page).then(r => r || res) : res;
    }).catch(() => caches.match(target, { ignoreSearch: true }).then(r => r || (nav ? caches.match(page) : Response.error())))
  );
});

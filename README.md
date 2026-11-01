# Feed Me

An RSS reader in a single HTML page that you can install as an app. It's seeded with your Feedly subscriptions.

## Run it

```sh
python3 serve.py          # → http://localhost:8080
```

Open the URL, then use **Install** in Chrome or Edge (the icon in the address bar), or **Add to Dock** in Safari.

`serve.py` (standard library only) serves the app **and** acts as its private feed proxy. Browsers can't read most RSS feeds directly because of CORS, and as of late 2026 the free public CORS proxies are dead, rate-limited or behind a paywall.

### Using it on your phone or hosting it

Put `index.html`, `sw.js`, `manifest.webmanifest`, and the `icon*` files on any HTTPS static host (GitHub Pages, Netlify, Cloudflare Pages). Then deploy `proxy-worker.js` as a free Cloudflare Worker and add its URL as the first line under **Settings → CORS proxies**:

```
https://feedme-proxy.<you>.workers.dev/?url={url}
```

With no proxy of your own, Feed Me falls back to rss2json.com: feeds only, about 10 items each, and no full-article text.

### Hosting on Home Assistant

```sh
./deploy-ha.sh            # → https://homeassistant.local/local/feed-me/index.html
```

This copies the app to `/config/www/feed-me` over SSH. It reuses the icon-inlining and live-check scripts and the CA certificate from `~/work/home-view` (set `HOME_VIEW` to point somewhere else). Home Assistant's `/local/` returns **403 for a bare folder URL**, so always open and install from `…/index.html`. Home Assistant can only serve files, so there feeds go through the rss2json fallback.

## Features

- Three panes on desktop, a drawer on tablet, and a slide-over reader on phone (the back gesture works)
- Folders, unread counts, Last 24 hours, Starred, search, unread/all filter, and articles grouped by day
- Reading view: serif or sans, adjustable size and line width, Auto/Light/Sepia/Dark themes, reading progress bar, an "Up next" card
- **Full article**: for feeds that only send a teaser, press `t` to pull the text from the original page
- Works offline: articles live in IndexedDB and the app shell is cached by a service worker
- Add a feed by pasting any site URL; it finds the feed automatically. Pasting a URL anywhere in the app opens Add.
- OPML import (file picker, drag-and-drop, or opening `.opml` files with the installed app) and export
- Auto-refresh, unread badge on the app icon, cleanup of old read articles (starred ones are kept forever)
- Keyboard: `j/k` move, `space` page through, `n` next unread, `o` open, `s` star, `m` read/unread, `t` full text, `r` refresh, `Shift+A` mark all read, `/` search, `?` shows all shortcuts

All data stays on the device.

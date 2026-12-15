# Feed Me

An RSS reader in a single HTML page that you can install as an app. A first launch picks from a few topics of public feeds and podcasts (or starts empty).

Zero third-party dependencies, no developer server, no accounts, and no tracking — feeds come straight from their publishers and your data stays on your own devices (or optionally syncs through your own Home Assistant). See [Data Sovereignty in Feed Me](docs/ethos.md) for the principles and how the code enforces them.

## Run it

```sh
python3 serve.py          # → http://localhost:8080
```

Open the URL, then use **Install** in Chrome or Edge (the icon in the address bar), or **Add to Dock** in Safari.

`serve.py` (standard library only) serves the app **and** acts as its private feed proxy (same `./proxy/…` format as the Home Assistant setup below). Browsers can't read most RSS feeds directly because of CORS, and as of late 2026 the free public CORS proxies are dead, rate-limited or behind a paywall.

### Using it on your phone or hosting it

Put `index.html`, `sw.js`, `manifest.webmanifest`, and the `icon*` files on any HTTPS static host (GitHub Pages, Netlify, Cloudflare Pages). Then deploy `proxy-worker.js` as a free Cloudflare Worker and add its URL as the first line under **Settings → CORS proxies**:

```
https://feedme-proxy.<you>.workers.dev/?url={url}
```

With no proxy of your own, Feed Me falls back to rss2json.com: feeds only, about 10 items each, and no full-article text. (The iPhone app never uses a proxy: it reads feeds itself.)

### Hosting on Home Assistant

```sh
./deploy-ha.sh            # app → https://homeassistant.local/local/feed-me/
nginx/install.sh          # feed proxy + folder redirect for the NGINX SSL proxy add-on
nginx/check.sh            # read-only live check
```

`deploy-ha.sh` copies the app to `/config/www/feed-me` over SSH. It reuses the icon-inlining and live-check scripts and the CA certificate from `~/work/home-view` (set `HOME_VIEW` to point somewhere else).

The NGINX SSL proxy add-on gets two extras from `nginx/`. They take effect only with the add-on option `customize.active: true` and an add-on restart. When restarting from the HA UI over HTTPS you'll see "Failed to restart": the UI is served through that same NGINX, so the restart cuts it off. The restart itself works.

- **Folder redirect:** HA's `/local/` answers 403 for a bare folder, so `/local/feed-me/` redirects to `index.html`.
- **Private feed proxy:** `/local/feed-me/proxy/<scheme>/<host>/<path>`. It follows redirects itself, verifies upstream TLS certificates, sends no cookies or auth upstream, and refuses IP addresses, ports, `.local`/LAN names and HA's internal `*.hass.io` names. Responses always come back as sandboxed `text/plain`: they're served from HA's own origin, where the Home dashboard keeps its token. Because HA's `/local/` is unauthenticated, only enable this proxy on a LAN-only Home Assistant (don't expose it to the public internet without adding authentication).

## iPhone app

`ios/` holds a native iPhone app around the same page: podcast audio that AirPods and the lock screen can always resume, feeds fetched directly (no proxy, never rss2json), feed icons from each publisher's own site (not Google's favicon service), the system share sheet and haptics, offline downloads, and Home Assistant sign-in and sync as an option. Things that only make sense in a browser (proxy settings, keyboard shortcuts, drag and drop) and YouTube channel search and suggestions (they read YouTube's own pages, which App Review doesn't allow, guideline 5.2.2) are web only, as is reading a Substack profile's list (an unpublished API). In the app a pasted YouTube channel page is read only for the feed it offers. See [ios/README.md](ios/README.md); releasing through TestFlight and the App Store is in [docs/app-store.md](docs/app-store.md).

`site/` is the app's public support page, privacy policy and YouTube player page, served at https://paulgibeault.github.io/feed-me/. Publish changes with `site/publish.sh`.

## Features

- Three panes on desktop, a drawer on tablet, and a slide-over reader on phone (the back gesture works)
- Folders, unread counts, Last 24 hours, Starred, search, unread/all filter
- **Rename or merge a folder**: long-press a folder in the sidebar (or its chip on a phone), or right-click it on a computer, and pick *Rename folder…*. Without a gesture (keyboard, VoiceOver): *Rename…* next to each folder in Feeds → Folders, or in View options while the folder is open. Giving it the name of another folder (in any case) merges the two under that folder's spelling ("Merge into ‘Technology’"); a folder can't be renamed to nothing (take a feed out of its folder in Feeds). Every feed in the folder moves at once and is dated, so the change syncs and wins on your other devices; the open folder, its open/folded state and your place in the list follow the new name, and Undo is in the toast. The first time Feeds opens with folders it shows a one-time tip about the long-press / right-click
- Group articles by day, feed or folder, each group with its own Mark read (with Undo) and collapse
- Phone: rich image cards (hero card leads each group), feed/folder shelves you swipe sideways, view chips, swipe a card right to mark read or left to star, pull to refresh, bottom reader toolbar, swipe from the left edge to go back. Layout (Auto/Cards/Compact) lives in the View sheet
- Reading view: serif or sans, adjustable size and line width, Auto/Light/Sepia/Dark themes, reading progress bar, an "Up next" card
- **Full article**: for feeds that only send a teaser, press `t` to pull the text from the original page
- Works offline: articles live in IndexedDB and the app shell is cached by a service worker
- Add a feed by pasting any site URL; it finds the feed automatically. Pasting a URL anywhere in the app opens Add.
- **YouTube**: paste a channel (`youtube.com/@name`), playlist or video link to follow that channel or playlist. Videos play in the reader (privacy-enhanced embed). YouTube Shorts are never shown
- **Find YouTube channels** (web app only; Add → YouTube…, or the bar at the top of Videos): search by name or topic; **Suggested for you** ranks channels YouTube recommends beside your channels' videos (up to 12 channels, cached 3 days, × hides one); a channel's view has **More like this**. No Google account or API key
- **Substack**: paste a publication or a post. In the web app, paste a `substack.com/@name` profile (yours works) to tick from its publications and the newsletters it subscribes to (when the profile shows them); they go in a Substack folder
- **Podcasts**: paste a podcast feed or an Apple Podcasts link (Spotify has no public feeds). Episodes play in a mini player that stays put while you browse: 15s back / 30s forward, 0.8–2× speed, lock-screen and headphone controls, and timestamps in show notes jump to that point. Each episode remembers where you stopped and is marked read when it finishes. New subscriptions bring in the last month of episodes (at least the latest three), not the whole back catalogue. `p` plays/pauses
- **Overcast import**: export from overcast.fm/account and import the OPML (Settings → Import…). Your subscribed podcasts land in a Podcasts folder (unsubscribed ones in the file are skipped), and the "all data" export also carries over which episodes you've played, deleted, or are partway through.
- **Play on TV** (web app on Home Assistant): a video's *Play on TV* opens the Home View hub (`/local/hub/index.html#theater?from=Feed%20Me&v=<id>:<title>&v=…`), which plays it on the Family Room TV, then the unread videos after it in the list, each when the one before ends. The hub runs the queue inside HA (`script.feedme_tv_queue`, in home-view's `ha/feedme.yaml`, built on its `script.watchlist_play`), so it keeps going with the phone locked, and it is where the start's progress and the TV's controls (play/pause, next, stop list, volume) live. Videos the hub reports played (`hv-yt-played` in the shared same-origin storage) are marked read when Feed Me sees them.
- Videos and Podcasts views appear in the sidebar (and as phone chips) once you follow any
- OPML import (file picker, drag-and-drop, or opening `.opml` files with the installed app) and export
- YouTube subscriptions import: in Google Takeout pick only *YouTube and YouTube Music → subscriptions*, then import the `subscriptions.csv` it contains (channels go in a YouTube folder)
- Auto-refresh, unread badge on the app icon, cleanup of old read articles (starred ones are kept forever)
- Keyboard: `j/k` move, `space` page through, `n` next unread, `o` open, `s` star, `m` read/unread, `t` full text, `r` refresh, `Shift+A` mark all read, `g` cycle grouping, `/` search, `?` shows all shortcuts
- **Home** (web app on Home Assistant, once signed in): a built-in feed with the household's events from the apps on HA, such as House Plants' "2 plants to water today" and "Rachel watered 4 plants" (`~/work/home-feed` has the format). It sits at the top of Subscriptions (and as a chip on the phone) for everyone. It can't be unsubscribed and is never synced or exported, so nobody misses it. Your own activity arrives already read. Events can carry buttons: links into the app (they open signed in, with the hub's hand-over) or HA service calls. Things that get done (a watered plant) or expire drop off by themselves, and Feed Me checks for new ones every minute while it's open. The first admin to open Feed Me creates the list (`todo.home_feed`, a Local To-do), and Feed Me clears expired events from it. (In the iPhone app, Home Assistant is strictly for syncing subscriptions and stars.)
- **Accounts** (on Home Assistant): each person signs in with their own HA account, and their subscriptions and starred articles live in their HA profile (`frontend/set_user_data`, key `feed_me`), so they follow them to every device. Read state, settings and the article cache stay on the device. Opening Feed Me from Home View's **Apps** tab signs in with the hub's session (its manifest's `home_view_signin` asks the hub to hand it over), so there's nothing to type; from Feed Me's own Home Screen icon it's a one-time sign-in. Changes merge by time per feed and per star (a feed's folder has its own time, `fat`, so renaming a folder on one device isn't undone by another device editing one of its feeds before it syncs; a device showing a folder renamed elsewhere follows it to the new name; removals leave a dated marker), so two phones don't undo each other. A device that someone else signs in on switches to their feeds.
- **First start**: a new account picks from the household's starter feeds, all ticked, grouped by folder, with one tap to untick a folder or everything. The starter list is an admin's subscriptions (Settings → Account → Starter feeds; the first admin device to sync sets it), kept in HA's shared frontend data. The phone in use before accounts keeps its subscriptions and stars: they become that person's.

Off Home Assistant (`serve.py`, other hosts) there's no account: everything stays on the device and a new install starts with a topic picker: News, Technology, Science, Podcasts and Videos (Adam Savage's Tested on YouTube) ticked, Design & Culture and Sports not, or Add your own. The topics' feeds live in `index.html` (`#starter-feeds`); `node scripts/check-starter-feeds.mjs` fetches every one and fails on anything broken, empty, stale (60 days) or with episodes not on https. Run it before changing the list or releasing. Closing the picker without choosing brings it back on the next launch.

## License

MIT, see [LICENSE](LICENSE). The name Feed Me and the app icon are not covered by the license for use in other published apps.

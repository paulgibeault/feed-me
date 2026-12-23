# Feed Me

A calm, private RSS, podcast, and video reader for iPhone (iOS 17+). On first launch, pick from a few topics of public feeds and podcasts (or start empty).

Zero third-party dependencies, no developer server, no accounts, and no tracking — feeds come straight from their publishers directly over HTTPS, and your data stays on your iPhone (or optionally syncs through your own Home Assistant). See [Data Sovereignty in Feed Me](docs/ethos.md) for the principles and how the code enforces them.

*(Note: the earlier standalone web PWA prototype and its proxy/self-hosting infrastructure have been retired in favor of the iOS app. The UI still lives in `index.html` (with `core.js`, `pair.js`, `app.js` and `app.css`, plain files with no build step) and `icon.svg`, bundled directly into the app at build time.)*

## iPhone app

`ios/` contains the native iOS app, which bundles `index.html`, its scripts and style sheet, and `icon.svg` into `FeedMe.app/web/` and backs it with native Swift subsystems: direct HTTPS fetching (no CORS proxies, never rss2json), native `AVPlayer` podcast & video playback with Lock Screen / AirPods controls and background downloads, publisher-sourced site icons, Home Screen & Lock Screen widgets, Siri & Shortcuts, the "Add to Feed Me" share extension, and optional Home Assistant sync.

- Architecture, native bridge, simulator tests, and local builds: [ios/README.md](ios/README.md)
- TestFlight & App Store release workflow: [docs/app-store.md](docs/app-store.md)
- Privacy & data sovereignty principles: [docs/ethos.md](docs/ethos.md)
- Public support page, privacy policy, and YouTube player wrapper: [`site/`](site/) (served at https://paulgibeault.github.io/feed-me/, published with `site/publish.sh`)

### Quick start (simulator / device)

```sh
ios/scripts/selftest-sim.sh      # build & run native audio, bundled storage, and intent self-tests
ios/scripts/uitest-sim.sh        # accessibility audits (XCUITest) at default and largest Dynamic Type
ios/scripts/install-device.sh    # build Release and install on a paired iPhone
```

## Features

- **Calm reading**: rich image cards (hero card leads each group), compact layout option, swipeable feed/folder shelves, view chips, swipe a card right to mark read or left to star, pull to refresh, edge-swipe back, and a clean reading view with serif or sans, adjustable size and line width, Auto/Light/Sepia/Dark themes, Dynamic Type, VoiceOver support, reading progress bar, and an "Up next" card.
- **Full articles & offline**: for feeds that only send a teaser, pull the full text from the original page, and automatically cache recent unread articles (with pictures) and new podcast episodes for offline reading and listening.
- **Folders**: group articles by day, feed, or folder, each with Mark read (with Undo) and collapse. Long-press a folder (or use Feeds → Folders / View options) to rename or merge folders.
- **Podcasts**: native `AVPlayer` audio with Lock Screen, Control Center, and AirPods controls, ±15/30 s skip, chapters, 0.8–2× speed, sleep timer, saved positions, clickable show-note timestamps, and automatic Wi-Fi-only background downloads.
- **YouTube & video feeds**: paste a YouTube channel (`youtube.com/@name`), playlist, or video link to subscribe via standard RSS autodiscovery / public oEmbed (YouTube Shorts are filtered out). Videos play via the privacy-enhanced wrapper (`site/yt.html`) with saved positions, chapters/timestamps, **Continue in YouTube** / queue handoff, Picture in Picture when you leave the app (a paired video in Inline mode hands off instead; use **Fullscreen (PiP)** for PiP), and **Pocket Handoff** to paired podcast audio when you lock your phone. Direct RSS video enclosures play natively via `AVPlayerViewController` with Picture in Picture.
- **Add feeds & import**: paste any site, newsletter, Substack publication/post, Apple Podcasts link, or podcast RSS feed, or share from Safari via **Add to Feed Me**. Import/export OPML (including Overcast exports with play state) and YouTube Takeout `subscriptions.csv`.
- **Widgets, Siri & Shortcuts**: *Listening* and *Unread* Home Screen and Lock Screen widgets, App Intents for Siri and Shortcuts, Spotlight, and `feedme://` links.
- **Optional Home Assistant sync**: sign in to your own Home Assistant to sync subscriptions and starred articles (`frontend/set_user_data`, key `feed_me`). Everything else stays strictly on-device.
- **Home** (signed in): the household's events from the [Home Feed](https://github.com/paulgibeault/home-feed) to-do list (`todo.home_feed`; the first admin to open Feed Me makes it), and **Send to…** an article to someone at home, with a Home Assistant notification to their phone (Settings can turn that off). `npm run check:home` tests it against `ios/scripts/mock_ha.py`.
- **Starter feeds**: the first-launch topic picker feeds live in `index.html` (`#starter-feeds`); run `node scripts/check-starter-feeds.mjs` before changing the list or releasing to verify every starter feed is healthy and serves HTTPS media.

## License

MIT, see [LICENSE](LICENSE). The name Feed Me and the app icon are not covered by the license for use in other published apps.

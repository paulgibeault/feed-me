# Feed Me for iPhone

A native iOS app around the bundled Feed Me interface. At build time the "Bundle web page"
build phase (`scripts/bundle-web.sh`) copies `../index.html` and `../icon.svg` into
`FeedMe.app/web/` and stamps the version meta with the app's version and build; `FeedMe/AppScheme.swift` serves them
as `feedme-app://app/index.html`. The app starts with no Home Assistant at all, and UI changes reach the app with a new build.
Native code provides what a web page can't do on iOS: podcast audio that AirPods and the lock screen can always
pause **and resume** (iOS freezes a web page a few seconds after its audio stops), direct HTTPS fetching, offline downloads, Siri and Shortcuts, `feedme://`
links, Home Screen and Lock Screen widgets, and "Add to Feed Me" in the share sheet (below).

The page and the app talk through `window.native` (injected by `FeedMe/bridge.js`). In `index.html`,
`NativeAudio` drives the native `AVPlayer` when `window.native.caps` includes `audio`.

| File | What it does |
| --- | --- |
| `FeedMe/WebViewController.swift` | The web view, the bridge, which links stay in the app (only Feed Me) and which open in a Safari sheet |
| `FeedMe/AppScheme.swift` | Serves the bundled page from `FeedMe.app/web/` as `feedme-app://app/` |
| `FeedMe/Migration.swift` | First launch: copies the data the HA-loaded app kept (below) |
| `FeedMe/AudioEngine.swift` | AVPlayer, lock screen info, remote commands (AirPods toggle, ±15/30 s, scrubbing), saved positions, Pocket Handoff crossfades |
| `FeedMe/StreamDoctor.swift` | Local playback checkpoint, audio session/route/network guardians, stall recovery watchdog, synchronous Pocket Handoff, on-device Flight Recorder |
| `FeedMe/NativeFetch.swift` | Feeds and pages fetched by the app (no proxy, works away from home) |
| `FeedMe/Downloads.swift` | Background episode downloads, played from the file |
| `FeedMe/HTTPS.swift` | https only: upgrades `http://` addresses, explains sites that have no https |
| `FeedMe/Auth.swift` | Home Assistant, optional: its address, native sign-in (`ASWebAuthenticationSession`), tokens in the Keychain (sync only) |
| `FeedMe/Shortcuts.swift` | App Intents (Siri, Shortcuts, Spotlight), `feedme://` links, links shared to Feed Me, the widgets' data; hands the page intents |
| `FeedMe/bridge.js` | The `window.native` object the page sees |
| `FeedMe/SelfTest.swift` | Debug-only self-test driven by `scripts/selftest-sim.sh` |
| `FeedMe/AuthSelfTest.swift` | Debug-only Home Assistant self-test driven by `scripts/authtest-sim.sh` against `scripts/mock_ha.py` |
| `FeedMe/Tour.swift` | Debug-only walk through the screens a new person sees, for screenshots (`scripts/tour-sim.sh`) |
| `FeedMeUITests/` | XCUITest: Xcode's accessibility audit on each screen, with local fixture feeds (`scripts/uitest-sim.sh`) |
| `FeedMe/StoreShots.swift` | Debug-only driver for the App Store screenshots (`scripts/store-shots.sh`): runs steps fetched from the demo server, shows the real widget views on a wallpaper |
| `FeedMe/ShowArt.swift` | The shows' pictures for the Listening widget: fetched, cropped square and kept in the App Group |
| `FeedMe/ImageStore.swift` | Pictures saved for offline reading, and each site's icon (`feedme-img://`) |
| `FeedMe/NativeSelfTest.swift` | Debug-only check of intents, links, sharing and the widgets' data, driven by `scripts/nativetest-sim.sh` |
| `Shared/SharedStore.swift` | What the app shares with its extensions (App Group, or the app's own defaults without one): page and player snapshots; shared links, one file each |
| `WidgetsShared/` | In the app and the widgets: the podcast intents the widget buttons run, widget entries and views |
| `Widgets/` | The widget extension (`<bundle id>.widgets`): Listening and Unread widgets, its privacy manifest |
| `Share/` | The share extension (`<bundle id>.share`): "Add to Feed Me", its privacy manifest |
| `FeedMe/PrivacyInfo.xcprivacy` | Privacy manifest: no tracking, no data collected, required-reason APIs |
| `Config/Base.xcconfig` | Team, bundle ID, version, export compliance, `FEEDME_EXTENSIONS` (widgets and share extension on or off) |
| `Config/AppGroup.entitlements` | The App Group, used by all three targets when the extensions are on |
| `Config/Widgets-Info.plist`, `Config/Share-Info.plist` | The extensions' `NSExtension` keys |
| `scripts/embed-extensions.sh` | Build phase: puts the extensions into `FeedMe.app/PlugIns` only when they are on |
| `FeedMe/Assets.xcassets/AppBackground` | The page's background, light and dark: the launch screen (`Info.plist` `UILaunchScreen`) and the web view before the page paints |

## An app, not a web page

In the app (`window.native.caps` has `auth`) the page adds the class `app` to `<html>` and:

- shows a first-launch topic picker (as the web app does away from Home Assistant; `#starter-feeds` in `index.html`,
  checked by `node scripts/check-starter-feeds.mjs`), with podcasts among the defaults so the player is one tap away;
- hides what only makes sense in a browser: Settings → Network (CORS proxies), keyboard shortcut hints and the `?`
  overlay, the drag-and-drop banner; and YouTube channel search, "Suggested for you" and "More like this", which read
  YouTube's own pages (App Review guideline 5.2.2); and a Substack profile's list (Substack's unpublished API).
  Following a channel stays, through standard feed autodiscovery only: `/channel/UC…` and playlist (`list=`)
  addresses map straight to YouTube's public feed, and an `@handle`, `/c/` or `/user/` page is read once for its
  `<link rel="alternate">` feed (no internal page data; a video's address asks for the channel's instead). Playing
  through YouTube's embed stays, and so do a Substack publication's or post's own feed;
- never uses a proxy (not even rss2json): the app reads every feed and page itself. A feed that only worked through
  rss2json shows its error in the app;
- loads feed icons from the publisher (`findIcon`: the site's apple-touch-icon or `<link rel=icon>`, else
  `/favicon.ico`), kept by `icon.save` and fetched afresh monthly. "No icon" is remembered (a week) only when the
  site answered; a network failure is retried. YouTube channels keep the letter. The web app still uses Google's
  favicon service, because a web page can't read other sites without a proxy;
- shares through the system share sheet (`share`) and taps the haptic engine (`haptic`) on swipe thresholds, starring,
  pull to refresh and Mark read;
- doesn't pinch-zoom (viewport `user-scalable=no`): the whole interface follows the iPhone's text size instead
  (Dynamic Type, below), and the reader's own text size adds to it. Buttons, lists and toolbars
  have no text selection or callouts (article text stays selectable). Natively: no link previews, no rubber band of
  the whole page;
- has an About section in Settings (version, privacy policy, support page, licence) and puts Home Assistant below
  the reading settings, empty with a placeholder, and without a new account ever being offered the built-in
  household list (an admin's starter list, or else the topics).

The first-launch topics show until the device has picked once (`feedme.picked`, set by any non-empty list or by
"Start with no feeds"), so an empty list saved without a choice (connect Home Assistant, then disconnect) keeps them.

## Accessibility

**Dynamic Type.** The page reads the iPhone's text size from WebKit's `-apple-system-body` font (17 px at the default
size, 14 to 23 for the standard sizes, up to 53 for the largest accessibility size) with a hidden probe at the top of
`index.html`, and watches it (a `ResizeObserver`), so a change in Settings or Control Center applies at once. As iOS's
own text styles do, every size grows by the same number of points (`--fa`, body − 17): list titles, snippets, the
reader (its own Text size plus `--fa`), settings, dialogs and empty states. Bars, chips, toolbar buttons, the mini
player and the full player's controls stop growing at the largest standard size (`--fc`, at most +6), as iOS's bars
do, and their icons and buttons grow with them (`--sc`). From Extra Extra Large (`dt-xl`) the list's title moves under
its buttons, the first card is no longer a headline over its picture, the mini player keeps only play and close, and
the reader's previous/next buttons go (Up next stays at the end of each article); at the accessibility sizes (`dt-ax`)
titles and labels wrap instead of being cut short. The sizes below the default keep the default (the smallest text is
11 px). The web app has `--fa` = 0 and is unchanged. The native error view uses the body text style.

**VoiceOver.** Each article in a list is one button whose label starts with its title (then the source, kind, age,
unread, starred); group names are headings; counts are read as "12 unread". Toggles carry their state (`aria-pressed`
on Star, Full article, chips, the settings' choices; `aria-expanded` on groups and folders), the play buttons say
Play or Pause, the position slider reads "1:23 of 45:00, 43 minutes left" and moves with a swipe up or down. Dialogs
are named by their titles and modal (`showModal`); the full-screen player, the drawer and the reader on a phone make
what's behind them `inert` (at once, not on the next frame, so focus can move), and focus moves into them and back:
the article's title, Close player, then the list item or the Play button that opened them. Toasts are spoken by iOS (`announce` over the bridge;
the web app uses a live region, `#announce`). A card's swipe actions (read, star) are the reader's own buttons. A
checkbox covers its whole row, so the row is one control named by its label's texts joined with commas ("News, NPR
News, BBC News, Al Jazeera"); its box and tick are drawn by the page (positioned, not a grid, which iOS 17 lays out
differently). A settings row's choices and lists are labelled by the row's own text (`aria-labelledby`). Nothing needs a gesture: a long-press on a folder (its menu: Rename folder…, Mark folder as read) has buttons for the same
in Feeds → Folders and in View options while the folder is open, and the rename dialog opens with the focus in its
name field and gives it back to the folder's row (under its new name) when it closes. On the web,
a list row takes Enter or Space only when it isn't the open article, so after a click Space still pages the article
and Enter opens the original, and the keyboard's focus follows j / k.

**Contrast.** Text in `--muted` and `--accent` is at least 4.5:1 on every background of its theme (Light, Sepia,
Dark), `--faint` is for icons only (3:1), and `--on-accent` is the text on an accent fill (white, dark in Dark).

**Audits.** `scripts/uitest-sim.sh` runs `FeedMeUITests`: a fresh install with fixture feeds served from the Mac (no
internet), through the first-launch picker, add, list, article, podcast episode, player, settings, Feeds and renaming a folder, with Xcode's
`performAccessibilityAudit()` on each, at the default text size and the largest accessibility size, on iOS 17 and
iOS 18 (`ios/scripts/uitest-sim.sh "iPhone 15 Pro"`, `"iPhone 16 Pro"`; a name or a simulator id). It excuses one
kind of issue (`ignored(_:)`): "hit area too small" on plain text, which WebKit reports as pressable; every other
issue fails the test. Screenshots land in `$WORK/shots`. XCUITest can't see `aria-pressed`, so the test checks the
star through the article's label in the list ("…, Starred"). The widgets and the share extension (PR #23) aren't
audited: XCUITest can't place a widget or open the share sheet's extension; their views label themselves (SwiftUI).

**Full articles.** `extractArticle` keeps the story's own part of the page; `tidyLead` then drops the page's chrome
before the first real paragraph (bylines, dates, share and save buttons, breadcrumbs, the title again), and nothing
else: pictures, embeds, figures, line breaks, and ledes or standfirsts that merely start with "By…" or hold a date stay.
`node scripts/check-extract.mjs` (Playwright) runs its synthetic cases; with `--pages DIR --base OLD.html` it also
compares saved pages, and NPR, Wired and Ars Technica pages must come out exactly as before.

## https only

The app has no App Transport Security exception for the internet (`Info.plist` sets only `NSAllowsLocalNetworking`,
which covers unqualified names, `*.local` and IP addresses, for development). Feeds still name `http://` addresses, so
every native path (`fetch`, `image.save`, `audio.load`, `audio.meta` artwork, downloads, and redirects that
`NativeFetch`/`ImageStore` follow) asks for the same address over https (`URL.upgradedToHTTPS`); in the page,
`toHttps()` / `httpsHtml()` do the same for article pictures and media, in the app only. A site with no https fails
with "This site only works over http, which the app doesn't allow", which the page shows. Subscriptions keep their
stored addresses; one added in the app by an `http://` address is stored as https when that works.

## Bridge v1

| Call (page → app) | |
| --- | --- |
| `native.call('audio.load', {url, at, rate, video})` | Load an episode or direct video feed (kept if already loaded; the app's own saved position wins) |
| `audio.play` / `audio.pause` / `audio.seek {t}` / `audio.rate {r}` / `audio.unload` | Player controls |
| `audio.video {play}` | Present Apple's native `AVPlayerViewController` over the shared `AVPlayer` (PiP, AirPlay, detaches on lock so audio keeps playing; cap `video`) |
| `audio.yield {active}` | Temporarily yield remote commands and Now Playing while an inline YouTube video is playing so AirPods don't resume a paused podcast |
| `audio.meta {title, artist, art}` | Lock screen title, show, artwork |
| `audio.state` | Current state |
| `audio.sleep {secs}` | Sleep timer (0 cancels); runs while the page is frozen |
| `doctor.sync {…}` | Keep the native Local Playback Checkpoint refreshed (YouTube state, paired podcast episode, alignment offset, handoff flags; cap `doctor`) |
| `doctor.log` / `doctor.clear` / `doctor.reset` / `doctor.note {tag, detail}` | Local-only Flight Recorder ring buffer and checkpoint reset for audio route, interruption, network handoff, recovery, and Pocket Handoff diagnostics |
| `openApp {url}` | Open a link via iOS Universal Links (e.g. YouTube at the current timestamp), falling back to a Safari sheet if no app handles it (cap `openApp`) |
| `icon.save {url}` | Fetch a site's icon, keep it as a PNG of at most 128 px → its `feedme-img://` address (cap `icons`) |
| `share {url, title}` | The system share sheet for a link (cap `share`) |
| `haptic {style}` | `light`, `medium`, `success` or `selection` (cap `haptics`) |
| `announce {text}` | Speak a message with VoiceOver (a toast), if it's running (cap `announce`) |
| `theme {style}` | `light`, `dark` or `auto`: the page's theme. The window takes it (`overrideUserInterfaceStyle`), so the status bar's text suits the page; `auto` follows the iPhone (cap `theme`) |
| `fetch {url, timeout}` | Read a feed or page without CORS → `{status, url, text}` |
| `download.start` / `download.remove {url}`, `download.list {urls}` | Episode downloads; events on `native.on('download', …)` with `url, state, p` |
| `ha.set {url}` | Connect Home Assistant (checks `/auth/providers` answers), or disconnect with no `url`; a different HA signs out. The page then reloads with the new `native.ha` |
| `auth.state` | `{ha, signedIn, clientId}` |
| `auth.signIn {ha}` | Sign in with the system sheet at `<ha>/auth/authorize` (PKCE, redirect `feedme://auth-callback`) → `{access_token, expires}`. `ha` is used only while `native.ha` is unset (the page HA serves) |
| `auth.token {force}` | A current access token (refreshed by the app within a minute of expiry, or when forced) → `{access_token, expires}` |
| `auth.signOut` | Forget the session and revoke its refresh token |
| `auth.adopt {refresh_token, access_token, expires, clientId, ha, revoke}` | Take over the web app's own earlier sign-in (`feedme.ha`) when the Keychain is empty; refreshes keep its `clientId`. → `{adopted, reload}` |
| `intents.ready` | The page has registered `native.on('intent', …)` → the intents that arrived before it was ready; later ones come as events |
| `widget.snapshot {unread, starred, headlines, latest, next, rate, shows}` | What the widgets, Siri and Shortcuts know of the page: counts, the newest unread headlines `{id, title, source, date}`, the newest unplayed episode and the one after it `{id, title, show, url, art, position, duration}` (`next` is what Play Latest takes when `latest` was just played to the end while the page was frozen), and up to 12 podcasts and video channels `{id, title, kind: podcast\|video, unread, art, priority}`, priority first, then most unread, then newest (the Listening widget's grid) |

Bridge info: `native.ha` is Home Assistant's address (`https://homeassistant.local`), or null until it's connected
(UserDefaults `haURL`); `caps` includes `auth`, and `intents` (the two calls above and the `intent` event). Errors that mean "signed out" start with `AUTH: `.

`native.on('intent', x => …)` hands the page something to do: `{action: 'add', url, go}` (fill in Add, and when
`go` find the feed and subscribe at once; one dialog at a time; on a new install the first-launch topics stay open,
and what they then follow joins the added feed), `{action: 'open', view}` (unread, starred, podcasts,
today, all; unread and all set the Unread only switch as a tap would, and it stays; the other lists leave it alone),
`{action: 'article', id}`, `{action: 'feed', id}` (that feed's list, as the drawer opens it), `{action: 'play', id, episode}` (an episode Siri or the widget started: show it; `episode`
has its title, show, url, art, position and duration, which the page uses if it no longer has the article).

The app answers with `native.on('audio', s => …)` events (`s.type` is an `<audio>` event name:
loadedmetadata, timeupdate, play, pause, ended, error; `s` carries `url, t, d, paused, rate, video`),
`native.on('doctor', s => …)` stream-health status events, and
`native.on('app', s => …)` lifecycle events (`{state: 'background' | 'foreground', pip?, handoff?, …}`).
Only the Feed Me page itself (`feedme-app://app`, or the `-FeedMeURL` copy in a development build; main frame) can
use the bridge.

## YouTube & video feeds

YouTube's player won't play in a page with no web address (on `feedme-app://` it shows error 153), so in the app the
reader's video, and any YouTube iframe in an article, loads `https://paulgibeault.github.io/feed-me/yt.html?v=<id>`
(`../site/yt.html`, `YT_WRAPPER` in `index.html`) in a frame, and that page embeds youtube-nocookie.com from a real
https origin. It passes the player's state up (ready, playing/paused/ended, errors) and play/pause/seek down, only
with a parent whose origin is `feedme-app://app` and only with YouTube's origins. The reader shows a subtle control
bar below the video (Play/Resume/Pause with saved position, Back 15 s, Skip ad +1 min with Undo, Next, clickable
description timestamps) and a quiet platform handoff row (**Continue in YouTube** at the current timestamp, plus
**Queue N in YouTube** for unread walk queues via iOS Universal Links, falling back to a Safari sheet if the YouTube
app isn't installed). YouTube playback can be set to **Inline** (`playsinline=1`) or **Fullscreen (PiP)** (`playsinline=0`).
While a YouTube video plays, `audio.yield` prepares `.playback` audio, pauses any podcast, and yields
`MPRemoteCommandCenter` so AirPods don't accidentally resume a paused podcast (remote commands stay disabled whenever no
native episode is loaded, and PiP transitions are never force-paused). When a YouTube channel is paired with its podcast
RSS feed, **Pocket Handoff** (`StreamDoctor.swift`) pre-warms the matching episode and synchronously crossfades to native
`AVPlayer` audio on screen lock or app switch (so AirPods pause/resume works reliably while locked), then fast-resumes
YouTube on unlock when returning to the episode—respecting any AirPods pause while locked and supporting per-episode
ad/intro offset alignment. Direct RSS video enclosures (`video/mp4`, `.m4v`, `.mov`, HLS) play natively through
`AudioEngine`'s shared `AVPlayer` and Apple's `AVPlayerViewController` (`audio.video`), detaching the video surface on
lock so audio continues seamlessly and reattaching immediately on unlock. If the YouTube player page doesn't answer
(offline, not published) or YouTube reports an error, the picture link takes its place. A Debug build can use another
copy: `python3 -m http.server 8612 --directory site`, launch with `-ytWrapper http://localhost:8612/yt.html`;
`-FeedMeYTTest <video id>` logs a `SELFTEST yt` line (the direct embed's error 153, then the wrapped player's states).
The web app and desktop browsers embed YouTube directly with the same controls.

## Siri, Shortcuts, widgets and the share sheet

These give the app things a web page can't do (App Review guideline 4.2), all in `FeedMe/Shortcuts.swift`:

- **App Intents**, in Shortcuts, Spotlight and Siri with phrases (`FeedMeShortcuts`): Resume Podcast, Play Latest
  Episode, Pause Podcast, Open List (Unread, Starred, Podcasts, Last 24 Hours, All Articles), Add Feed. The podcast
  ones are `AudioPlaybackIntent`s: they play natively, without the page and with the app in the background (the
  episode the app last played, or the newest unplayed one from the page's snapshot), then tell the page which episode
  it is. Until the page loads it, the player's events carry a `gen` the page never uses (-1), so the page, which still
  has its own episode, ignores them. If the page starts up and reopens its own older episode (`audio.load` with
  `restore`), AudioEngine keeps the one playing (`pinned`) and tells the page again. "Resume" never restarts an episode
  played to the end: it plays the newest one instead. The others open the app and pass the page an `intent`.
- **`feedme://` links**: `feedme://add?url=<address>` (only fills in Add: any app or page can open a link),
  `feedme://open/<list>`, `feedme://article/<id>`, `feedme://feed/<id>` (a feed's list). `feedme://auth-callback` stays the Home Assistant sign-in's.
- **Widgets** (`Widgets/`): *Listening*, the episode in the player or the newest one, with a play/pause button that
  runs the podcast intents (small, medium, Lock Screen), and *Unread*, the count and newest headlines, each opening
  its article (small, medium, large, Lock Screen). Two hours after the last play or pause (or with nothing ever played)
  the Home Screen sizes of *Listening* turn to the shows: artwork tiles with unread badges, each opening its feed
  (`feedme://feed/<id>`), the first tile kept for the last episode (Resume) or, without one, the newest (Play); small
  2×2, medium 2×4. The Lock Screen sizes keep the episode. The timeline holds a second entry dated at the two-hour mark,
  so it turns without the app. The page sends `widget.snapshot` a second after its lists change,
  AudioEngine writes the player's state (with `updated`, when it last played) and a small copy of the episode artwork,
  and `FeedMe/ShowArt.swift` keeps a 180 px square copy of each show's picture in the App Group (fetched once per
  picture address, https only, removed when the show leaves the list). The app reloads only the widget whose data
  changed (a new play time alone reloads nothing).
- **"Add to Feed Me"** in the share sheet (`Share/`), for a web page or link. A share extension can't open its app, so
  the link waits in the App Group, one small file per link (written whole, removed once the app has it: no shared list
  two processes could both rewrite; a link already waiting isn't added again), and the app adds it with the page's usual feed discovery: at once if it's open
  (the extension posts a Darwin notification named after the App Group, e.g. sharing from Feed Me's own share sheet), else when it next comes to
  the front. Without an App Group it copies the link and says to paste it into Add.

**The free personal team can't have the widgets or the share extension.** They share data with the app through an
App Group, and a free team's provisioning profiles can't include App Groups (a device build fails with "Provisioning
profile … doesn't include the App Groups capability"). `Config/Base.xcconfig` sets `FEEDME_EXTENSIONS = YES` for the
paid Apple Developer Program team (`WM4T3HKW3U`), where automatic signing registers `<bundle id>.widgets`,
`<bundle id>.share` and the group `group.<bundle id>` (`docs/app-store.md`, Part 1). Anyone building a fork with a
free personal team can set `FEEDME_EXTENSIONS = NO` in `Config/Local.xcconfig`: the extensions still compile
(unsigned), `scripts/embed-extensions.sh` leaves them out of the app and no target asks for an App Group, while
Siri, Shortcuts, Spotlight and `feedme://` links work either way.

## Storage and the move from the HA-loaded app

The page keeps localStorage and IndexedDB under the origin `feedme-app://app` (both persist across relaunches; the
self-test checks it). Builds before the page was bundled loaded it from Home Assistant, so their data sits under
`https://homeassistant.local`. On the first launch of a bundled build, before the page starts, `Migration` opens an
empty page in that origin with `loadHTMLString(_:baseURL:)` (no network), exports localStorage and every IndexedDB
database as JSON, passes it through native in 1 MB chunks (never cut inside an emoji's surrogate pair, which would
arrive as U+FFFD) and writes it into the new origin: feeds, settings, read
state, the article cache, and the `feedme.ha` sign-in tokens, verbatim. It only adds (nothing already in the new
origin is replaced), never touches the old data, and is marked done in UserDefaults (`FeedMe.migration.ha`). If it
fails or takes over a minute the app says so, with Try again and Continue. Only one move runs at a time, and a run
that timed out is cancelled before it can write anything. Continue starts without the old data for this launch only:
the move runs again on the next launch, and that run lets the old settings and feed list win over what the skipped
launch wrote (each value it replaces is kept under `feedme.beforeMove.<key>`). An article both have (the skipped
launch fetched it again) gets the old record's fields over the new one's, so its read, done, played position, star and
saved text come back, and a field only the new copy has stays.

A new install (no data moved over) offers once, after its first feeds load, to mark everything from before today as
read.

## Build, test, install

```sh
ios/scripts/selftest-sim.sh        # simulator: build, serve this checkout, run the native-audio self-test,
                                   # then the bundled page: storage across relaunches and the data move
                                   # and finally nativetest-sim.sh (EXTENSIONS=NO builds as the free team does)
ios/scripts/nativetest-sim.sh      # simulator: intents, feedme:// links, sharing, widget data; draws the widgets
ios/scripts/authtest-sim.sh        # simulator: Home Assistant sign-in, adoption, sync, sign-out against a mock HA
ios/scripts/tour-sim.sh            # simulator: fresh install, screenshots of every screen a new person sees
                                   # (APPEARANCE=dark, CONTENT_SIZE=accessibility-extra-extra-extra-large)
ios/scripts/uitest-sim.sh          # simulator: accessibility audits of each screen (XCUITest), default and largest text
ios/scripts/store-shots.sh         # simulator: the App Store screenshots, from made-up demo content (store-demo.py, store-art.swift)
                                   # → ios/build/store-shots/<size>/NN-name.png and contact-sheet.png
ios/scripts/check-release.sh       # Release build: no Debug-only code or demo content, ATS, export compliance, extensions
ios/scripts/install-device.sh      # build Release and install on the paired iPhone
ios/scripts/testflight.sh          # archive Release and upload to App Store Connect for TestFlight
ios/scripts/testflight.sh --export-only   # archive and export an .ipa locally, no upload
```

- Team, bundle ID and version live in `Config/Base.xcconfig`, not the project file. To sign a fork with your
  own team, copy `Config/Local.example.xcconfig` to `Config/Local.xcconfig` (git-ignored) and edit it.
- With a free Apple ID (personal team) a direct install expires after **7 days**; rerun `install-device.sh`.
  Free teams can't use TestFlight: `testflight.sh` says so and stops.
- TestFlight needs the paid Apple Developer Program. `testflight.sh` sets a unique build number
  (`YYYYMMDDHHMM`) and signs in with an App Store Connect API key when `ASC_KEY_ID`, `ASC_ISSUER_ID` and
  `ASC_KEY_PATH` are set, otherwise with the account in Xcode. Enrollment, the app record, the key, testers and
  the 90-day build expiry are in `../docs/app-store.md`.
- `FeedMe/PrivacyInfo.xcprivacy` declares the required-reason APIs the app uses (UserDefaults, file
  timestamps). Add an entry there when new code uses another one (disk space, boot time, and so on). Each
  extension has its own (`Widgets/`: the App Group's UserDefaults, reason `1C8F.1`; `Share/`: none).
- The simulator needs no provisioning, so the self-tests build with the extensions on (`FEEDME_EXTENSIONS=YES` on the
  command line) and check they're registered; a device build with them on needs the paid team.
- A Debug build can load another copy of the page instead of the bundled one: launch with
  `-FeedMeURL http://localhost:8080/index.html` (`python3 ios/scripts/range_serve.py . 8080` serves one on localhost
  for the simulator; on an iPhone use `range_serve.py . 8080 0.0.0.0` and `-FeedMeURL http://<mac>.local:8080/index.html`;
  plain http is allowed only for local-network names). The self-test uses this for its audio run. Release builds always
  load the bundled page and ignore the argument.
- Debug builds are inspectable from Safari → Develop → *iPhone* → Feed Me.

## Home Assistant sign-in

Home Assistant is optional in the app and strictly for syncing subscriptions and stars: without it the app starts with the topic picker, and the Home feed and Play on TV stay web-only (on Home Assistant's own `/local/` origin). Settings → Home Assistant connects an address, signs in, signs out, and has "Don't sync on this phone" (`feedme.local`, the web app's "Use on this device only").

HA only redirects a sign-in to `feedme://auth-callback` if the **client_id page** declares it with
`<link rel="redirect_uri" href="feedme://auth-callback">` in its first 10 kB, and HA's own server fetches that page
(TLS verified with HA's own trust store; `homeassistant/components/auth/indieauth.py`). The app uses, in order: the
`haClientID` default alone (for development, e.g. `-haClientID http://mac.local:8080/index.html`); else
`https://paulgibeault.github.io/feed-me/` and `<ha>/local/feed-me/`, the one this HA accepted last first, then those
whose page (as the phone sees it) declares the redirect, public before HA-local. The public page needs an HA with
internet access; `<ha>/local/feed-me/` only works where HA can fetch its own address: plain http, or a certificate
HA's server trusts (not a household private CA). HA can't be asked up front which it accepts: it checks the redirect
only after the password (`POST /auth/login_flow` answers every client_id with the same login form), then shows
"Invalid redirect URI". So when the sheet is cancelled the app offers "Try the other sign-in method", and remembers
the one that signs in for that HA (`haClientIDWorked`). Existing sign-ins keep their own client_id
(`https://homeassistant.local/`), which HA checks on every refresh.

**Setting up the HA-local client_id page** (only needed when HA can't reach GitHub Pages): copy the public page into
HA's `www` folder, e.g. `scp site/index.html root@homeassistant.local:/config/www/feed-me/index.html`. Any page works as
long as `<link rel="redirect_uri" href="feedme://auth-callback">` is within its first 10 kB; HA serves it at
`<ha>/local/feed-me/`.

The plan for later milestones (sign-in, direct fetching, home AI) is in `../docs/ios-app-plan.md`.

# Feed Me for iPhone

A native shell around the Feed Me web app. It loads the page Home Assistant serves
(`https://homeassistant.local/local/feed-me/index.html`), so `../deploy-ha.sh` updates the app's screens too.
Native code adds what a web page can't do on iOS: podcast audio that AirPods and the lock screen can always
pause **and resume** (iOS freezes a web page a few seconds after its audio stops).

The page and the app talk through `window.native` (injected by `FeedMe/bridge.js`). In `index.html`,
`NativeAudio` stands in for the `<audio>` element when `window.native.caps` includes `audio`; everywhere
else (Safari, the Home Screen web app, desktop) `NATIVE` is null and nothing changes.

| File | What it does |
| --- | --- |
| `FeedMe/WebViewController.swift` | The web view, the bridge, which links stay in the app (Feed Me and HA sign-in) and which open in a Safari sheet, cached-page fallback away from home |
| `FeedMe/AudioEngine.swift` | AVPlayer, lock screen info, remote commands (AirPods toggle, ±15/30 s, scrubbing), saved positions |
| `FeedMe/NativeFetch.swift` | Feeds and pages fetched by the app (no proxy, works away from home) |
| `FeedMe/Downloads.swift` | Background episode downloads, played from the file |
| `FeedMe/HTTPS.swift` | https only: upgrades `http://` addresses, explains sites that have no https |
| `FeedMe/bridge.js` | The `window.native` object the page sees |
| `FeedMe/SelfTest.swift` | Debug-only self-test driven by `scripts/selftest-sim.sh` |
| `FeedMe/PrivacyInfo.xcprivacy` | Privacy manifest: no tracking, no data collected, required-reason APIs |
| `Config/Base.xcconfig` | Team, bundle ID, version, export compliance |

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
| `native.call('audio.load', {url, at, rate})` | Load an episode (kept if already loaded; the app's own saved position wins) |
| `audio.play` / `audio.pause` / `audio.seek {t}` / `audio.rate {r}` / `audio.unload` | Player controls |
| `audio.meta {title, artist, art}` | Lock screen title, show, artwork |
| `audio.state` | Current state |
| `audio.sleep {secs}` | Sleep timer (0 cancels); runs while the page is frozen |
| `fetch {url, timeout}` | Read a feed or page without CORS → `{status, url, text}` |
| `download.start` / `download.remove {url}`, `download.list {urls}` | Episode downloads; events on `native.on('download', …)` with `url, state, p` |

The app answers with `native.on('audio', s => …)` events: `s.type` is an `<audio>` event name
(loadedmetadata, timeupdate, play, pause, ended, error) and `s` carries `url, t, d, paused, rate`.
Only the Feed Me page itself (same scheme, host and port as `FeedMeURL`, main frame) can use the bridge.

## Build, test, install

```sh
ios/scripts/selftest-sim.sh        # simulator: build, serve this checkout, run the native-audio self-test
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
  timestamps). Add an entry there when new code uses another one (disk space, boot time, and so on).
- A development build can load another copy of the page: launch with `-FeedMeURL http://<mac>.local:8080/index.html`
  (`python3 serve.py` serves one; plain http is allowed only for local-network names).
- Debug builds are inspectable from Safari → Develop → *iPhone* → Feed Me.

The plan for later milestones (sign-in, direct fetching, home AI) is in `../docs/ios-app-plan.md`.

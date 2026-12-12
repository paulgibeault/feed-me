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
| `FeedMe/Auth.swift` | Home Assistant, optional: its address, native sign-in (`ASWebAuthenticationSession`), tokens in the Keychain, REST calls for the page |
| `FeedMe/bridge.js` | The `window.native` object the page sees |
| `FeedMe/SelfTest.swift` | Debug-only self-test driven by `scripts/selftest-sim.sh` |
| `FeedMe/AuthSelfTest.swift` | Debug-only Home Assistant self-test driven by `scripts/authtest-sim.sh` against `scripts/mock_ha.py` |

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
| `ha.set {url}` | Connect Home Assistant (checks `/auth/providers` answers), or disconnect with no `url`; a different HA signs out. The page then reloads with the new `native.ha` |
| `auth.state` | `{ha, signedIn, clientId}` |
| `auth.signIn {ha}` | Sign in with the system sheet at `<ha>/auth/authorize` (PKCE, redirect `feedme://auth-callback`) → `{access_token, expires}`. `ha` is used only while `native.ha` is unset (the page HA serves) |
| `auth.token {force}` | A current access token (refreshed by the app within a minute of expiry, or when forced) → `{access_token, expires}` |
| `auth.signOut` | Forget the session and revoke its refresh token |
| `auth.adopt {refresh_token, access_token, expires, clientId, ha, revoke}` | Take over the web app's own earlier sign-in (`feedme.ha`) when the Keychain is empty; refreshes keep its `clientId`. → `{adopted, reload}` |
| `ha.api {path, method, body}` | An HA REST call (`/api/…`) with the bearer token, from the app (the bundled page can't: CORS) → `{status, json}` |

Bridge info: `native.ha` is Home Assistant's address (`https://homeassistant.local`), or null until it's connected
(UserDefaults `haURL`); `caps` includes `auth`. Errors that mean "signed out" start with `AUTH: `.

The app answers with `native.on('audio', s => …)` events: `s.type` is an `<audio>` event name
(loadedmetadata, timeupdate, play, pause, ended, error) and `s` carries `url, t, d, paused, rate`.
Only the Feed Me page itself (same scheme, host and port as `FeedMeURL`, main frame) can use the bridge.

## Build, test, install

```sh
ios/scripts/selftest-sim.sh        # simulator: build, serve this checkout, run the native-audio self-test
ios/scripts/authtest-sim.sh        # simulator: Home Assistant sign-in, adoption, sync, sign-out against a mock HA
ios/scripts/install-device.sh      # build Release and install on the paired iPhone
```

- Signing uses the team in the project (`DEVELOPMENT_TEAM`). With a free Apple ID the install expires after
  **7 days**; rerun `install-device.sh`. A paid developer account allows TestFlight instead.
- A development build can load another copy of the page: launch with `-FeedMeURL http://<mac>.local:8080/index.html`
  (`python3 serve.py` serves one; plain http is allowed only for local-network names).
- Debug builds are inspectable from Safari → Develop → *iPhone* → Feed Me.

## Home Assistant sign-in

Home Assistant is optional in the app: without it the app starts with the built-in feeds, and the Home feed, Play on
TV and sync stay hidden. Settings → Home Assistant connects an address, signs in, signs out, and has
"Don't sync on this phone" (`feedme.local`, the web app's "Use on this device only").

HA only redirects a sign-in to `feedme://auth-callback` if the **client_id page** declares it with
`<link rel="redirect_uri" href="feedme://auth-callback">` in its first 10 kB, and HA's own server fetches that page
(TLS verified with HA's own trust store; `homeassistant/components/auth/indieauth.py`). The app uses, in order: the
`haClientID` default (for development, e.g. `-haClientID http://mac.local:8080/index.html`), then the first of
`https://paulgibeault.github.io/feed-me/` and `<ha>/local/feed-me/` whose page (as the phone sees it) declares the
redirect, else the public page. `<ha>/local/feed-me/` only works where HA can fetch its own address: plain http, or a
certificate HA's server trusts (not a household private CA). Existing sign-ins keep their own client_id
(`https://homeassistant.local/`), which HA checks on every refresh.

The plan for later milestones (sign-in, direct fetching, home AI) is in `../docs/ios-app-plan.md`.

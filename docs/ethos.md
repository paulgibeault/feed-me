# Data Sovereignty in Feed Me

What you read, watch, and listen to is a map of your attention. Most modern feed readers and podcast apps centralize that graph on a vendor's servers, gate it behind an account, bundle third-party SDKs, and trap your history in a proprietary service that can change terms, monetize your habits, or shut down.

Feed Me is built as a working counter-example: **your device is the client, your feeds come straight from their publishers, your data stays on hardware you control, and the entire codebase is small enough to read and verify yourself.**

---

## 1. Zero third-party code dependencies

Data sovereignty starts with knowing what code is actually running on your machine.

- **Web app (`index.html`, `sw.js`, `site/`):** Plain HTML, CSS, and JavaScript. System font stacks, inline SVG icons, local assets. No npm packages, no build bundler, no CDN scripts, no web fonts, and no analytics, advertising, or crash-reporting code.
- **iPhone app (`ios/`):** Built exclusively on Apple's first-party system frameworks (`SwiftUI`, `UIKit`, `WebKit`, `AVFoundation`, `AVKit`, `MediaPlayer`, `SafariServices`, `AuthenticationServices`, `CryptoKit`, `ImageIO`, `Network`, `AppIntents`, `WidgetKit`, `UniformTypeIdentifiers`). Zero Swift packages, CocoaPods, or third-party binaries.
- **Local server (`serve.py`):** Python standard library only.

There is no dependency tree of hundreds of transitive packages sitting between you and your reading list.

---

## 2. No developer server, no account with us

Feed Me has no backend service, no cloud database, no user accounts, and no telemetry endpoint. The author has no way to see who installed the app, what they subscribe to, what they read or star, or when they open it.

Every Apple privacy manifest in the app and its extensions ([FeedMe/PrivacyInfo.xcprivacy](../ios/FeedMe/PrivacyInfo.xcprivacy), [Widgets/PrivacyInfo.xcprivacy](../ios/Widgets/PrivacyInfo.xcprivacy), [Share/PrivacyInfo.xcprivacy](../ios/Share/PrivacyInfo.xcprivacy)) declares `NSPrivacyTracking = false` and an empty `NSPrivacyCollectedDataTypes` list — not as a policy promise, but because there is nowhere for data to go.

---

## 3. Direct to the publisher, cookie-less, HTTPS-only

In the iPhone app, Feed Me talks straight to the sites you choose to follow:

- **No middleman proxies:** Feeds, full articles, images, site icons, and podcast episodes are fetched directly by native code (`NativeFetch.swift`, `ImageStore.swift`, `Downloads.swift`, `AudioEngine.swift`). The iPhone app never uses a CORS proxy, never falls back to `rss2json.com`, and never falls back to a WebView `fetch()`.
- **No third-party favicon service:** Site icons are discovered from the publisher's own site (`findIcon` in `index.html`), shrunk locally to ≤128 px PNGs in `ImageStore.swift`, and cached on-device — Google's favicon service is never contacted by the iPhone app.
- **Cookie-less and cache-isolated:** Native HTTP sessions use `.ephemeral` configurations with cookies disabled (`httpShouldSetCookies = false`, `httpCookieAcceptPolicy = .never`) and `urlCache = nil`, and background episode downloads disable cookies too.
- **HTTPS-only to the internet:** `Info.plist` has no App Transport Security internet exception (`NSAllowsLocalNetworking` covers local-network names only). Legacy `http://` URLs in feeds, images, redirects, and enclosures are upgraded to `https://` (`HTTPS.swift` and `toHttps()`/`httpsHtml()` in `index.html`); sites without working HTTPS fail with a clear explanation instead of silently downgrading.

On the **web**, browsers enforce CORS so a static page cannot read most RSS feeds directly. Feed Me therefore ships three self-hostable private proxies — [serve.py](../serve.py) for your own computer, [nginx/](../nginx/) for a LAN Home Assistant, and [proxy-worker.js](../proxy-worker.js) for your own Cloudflare Worker — so even in a browser you don't have to hand your subscription list to a third-party aggregator.

---

## 4. Local-first storage and lossless exit

Your reading life lives on your device, in open formats you can take with you at any time:

- **On-device storage:** Subscriptions, articles, read/unread state, stars, playback positions, offline full articles, cached pictures, and downloaded episodes live in your browser or app container (`localStorage`, `IndexedDB`, and `Application Support`, excluded from iCloud backup for regenerated caches). Widgets and "Add to Feed Me" share only a small on-device summary through the app's own App Group (`SharedStore.swift`), with Lock Screen titles marked `.privacySensitive()`. Deleting the app deletes all of it.
- **Open standards in and out:** Feed Me reads standard RSS, Atom, and JSON Feed, imports OPML (including Overcast history) and YouTube Takeout CSVs, and exports your full subscription list as standard OPML 2.0 in one tap. Leaving Feed Me costs nothing.

---

## 5. Sync on *your* hardware, strictly scoped

Cross-device sync is entirely optional — Feed Me works indefinitely with no server at all. If you already run [Home Assistant](https://www.home-assistant.io/) on your own hardware, you can sign in to keep subscriptions and starred articles in step across your devices:

- **Your server, your rules:** Subscriptions and stars are stored in your own Home Assistant user profile (`frontend/get_user_data` / `frontend/set_user_data`, key `feed_me`). Read state, settings, playback positions, and cached articles stay on each device.
- **Standard, minimal auth:** Sign-in uses Home Assistant's OAuth flow with random `state` and PKCE S256 (`ASWebAuthenticationSession` with `prefersEphemeralWebBrowserSession = true` on iOS; `Auth.swift`). Refresh tokens live in the iOS Keychain (`kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly`) and are revoked on sign-out.
- **Sync-only in the iPhone app:** The iPhone app exposes no Home Assistant REST bridge and never creates integrations, reads home entities, or calls Home Assistant services. Signing in gives Feed Me sync — nothing else. *(Household extras like the Home feed and Play on TV exist only when Feed Me is served directly from your own Home Assistant's `/local/` web origin.)*

---

## 6. Treating untrusted feeds as untrusted input

Sovereignty also means protecting the user's device and local network from hostile content in public feeds:

- **Strict allowlist sanitization:** Every article body passes through `sanitize()` in `index.html`, which drops active and legacy/rawtext elements (`script`, `style`, `svg`, `math`, `form`, `object`, `embed`, `noembed`, `noframes`, `xmp`, `plaintext`, etc.), strips unrecognized attributes and known tracking pixels, enforces `http(s)` (and `mailto:` on `<a href>` only) via `safeUrl()` across links, images, `srcset`, enclosures, and synced data, and rewrites YouTube article embeds to `youtube-nocookie.com`.
- **Nonce-locked Content Security Policy:** In the iPhone app, `AppScheme.swift` serves `index.html` with a fresh random nonce per load (`script-src 'nonce-…'`, no `'unsafe-inline'` for scripts), `object-src 'none'`, `base-uri 'none'`, `form-action 'none'`, `frame-ancestors 'none'`, `frame-src` restricted to explicit embed origins, and `connect-src` restricted to `'self'` plus only your configured Home Assistant WebSocket origin (if connected).
- **Tight native boundaries:** The native bridge (`WebViewController.swift`) accepts calls only from Feed Me's own main frame (`isFeedMe`), validates `http(s)` schemes on every URL argument, opens external links in `SFSafariViewController` (or `mailto:` only — never arbitrary app URL schemes), restricts `WKDownload` to main-frame responses with sanitized filenames, and serves offline images only by exact 32-hex filenames (`ImageStore.swift`).
- **Hardened self-hosted proxies:** `serve.py`, `proxy-worker.js`, and `nginx/` all return proxied bodies as sandboxed `text/plain; charset=utf-8` with `X-Content-Type-Options: nosniff` and `Content-Security-Policy: sandbox; default-src 'none'`, enforce size/decompression limits, verify upstream TLS, and block private/loopback/local-network SSRF targets.

---

## 7. Honest boundaries: every external host Feed Me can contact

Real data sovereignty means stating plainly where external hosts are still involved, and why:

| Destination | When it's contacted | Why & how it's minimized |
| --- | --- | --- |
| **Publishers you subscribe to** | Refreshing feeds, reading articles, loading images/icons, playing/downloading podcasts; and (when offline saving is on in the iPhone app) pre-fetching recent unread teaser articles and their first few pictures | Fetched directly without cookies and with `referrerpolicy="no-referrer"`. Publishers see your IP address, as with any browser. |
| **GitHub Pages (`paulgibeault.github.io/feed-me/`)** | (1) Playing a YouTube video in the iPhone app (`yt.html`); (2) Once per Home Assistant sign-in (`client_id` metadata page) | Static HTML hosted by GitHub Pages — no backend, no cookies, no storage. `yt.html` exists only because YouTube refuses playback inside a custom-scheme (`feedme-app://`) page (error 153) and relays messages only with `feedme-app://app`. For offline/private HA setups, `<ha>/local/feed-me/` works as the fallback `client_id`. |
| **YouTube (`youtube-nocookie.com`, `i.ytimg.com`)** | Opening a YouTube feed item or an article that embeds one | Uses Google's privacy-enhanced embed domain (`youtube-nocookie.com`); falls back to a thumbnail link when offline. The iPhone app never scrapes YouTube search or recommendations. |
| **Other article embeds** | Opening an article that embeds Vimeo, SoundCloud, Spotify, or Twitch | Restricted to explicit `/embed/` allowlists inside sandboxed iframes; all other iframes are turned into plain links. |
| **Apple iTunes lookup (`itunes.apple.com/lookup`)** | Only when you paste an Apple Podcasts link into Add | Sends only the numeric podcast ID to resolve its public RSS feed URL. |
| **Your Home Assistant** | Only if you explicitly enter its address and sign in | Your own server; sync-only in the iPhone app. |
| **Web-only fallbacks (`rss2json.com`, `google.com/s2/favicons`)** | Web browser version only, when you don't run a private proxy | Browsers can't read cross-origin feeds or site icons directly. Configurable/removable in Settings → CORS proxies; completely absent in the iPhone app. |

---

## 8. Don't take our word for it — verify it

Every claim above can be checked directly against this repository:

```sh
# 1. Confirm zero third-party code dependencies
grep -rn "^import " ios/ serve.py scripts/
grep -E "XCRemoteSwiftPackageReference|packageProductDependencies" ios/FeedMe.xcodeproj/project.pbxproj || echo "No external Swift packages"

# 2. Verify Release binary: no Debug/demo code, ATS local-only, privacy manifests clean
ios/scripts/check-release.sh

# 3. Verify iOS networking: HTTPS-only upgrades, direct fetching, local storage, nonce CSP
ios/scripts/selftest-sim.sh "iPhone 16 Pro"

# 4. Verify iOS Home Assistant integration is strictly sync-only (no REST/todo/service calls)
AUTH_BYPASS=1 ios/scripts/authtest-sim.sh "iPhone 16 Pro"

# 5. Verify static site pages (support, privacy policy, yt.html)
python3 scripts/check-site.py
```

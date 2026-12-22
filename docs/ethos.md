# Data Sovereignty in Feed Me

What you read, watch, and listen to is a map of your attention. Most modern feed readers and podcast apps centralize that graph on a vendor's servers, gate it behind an account, bundle third-party SDKs, and trap your history in a proprietary service that can change terms, monetize your habits, or shut down.

Feed Me is built as a working counter-example: **your iPhone is the client, your feeds come straight from their publishers, your data stays on hardware you control, and the entire codebase is small enough to read and verify yourself.**

---

## 1. Zero third-party code dependencies

Data sovereignty starts with knowing what code is actually running on your device.

- **Native shell (`ios/`):** Built exclusively on Apple's first-party system frameworks (`SwiftUI`, `UIKit`, `WebKit`, `AVFoundation`, `AVKit`, `MediaPlayer`, `SafariServices`, `AuthenticationServices`, `CryptoKit`, `ImageIO`, `Network`, `AppIntents`, `WidgetKit`, `UniformTypeIdentifiers`). Zero Swift packages, CocoaPods, or third-party binaries.
- **Bundled interface (`index.html`):** Plain HTML, CSS, and JavaScript bundled inside the app at build time and served from on-device storage (`feedme-app://app/` via `AppScheme.swift`). System fonts, inline SVG icons, local assets — no npm packages, no CDN scripts, no web fonts, and no analytics, advertising, or crash-reporting code.

There is no dependency tree of hundreds of transitive packages sitting between you and your reading list.

---

## 2. No developer server, no account with us

Feed Me has no backend service, no cloud database, no user accounts, and no telemetry endpoint. The author has no way to see who installed the app, what they subscribe to, what they read or star, or when they open it.

Every Apple privacy manifest in the app and its extensions ([FeedMe/PrivacyInfo.xcprivacy](../ios/FeedMe/PrivacyInfo.xcprivacy), [Widgets/PrivacyInfo.xcprivacy](../ios/Widgets/PrivacyInfo.xcprivacy), [Share/PrivacyInfo.xcprivacy](../ios/Share/PrivacyInfo.xcprivacy)) declares `NSPrivacyTracking = false` and an empty `NSPrivacyCollectedDataTypes` list — not as a policy promise, but because there is nowhere for data to go.

---

## 3. Direct to the publisher, cookie-less, HTTPS-only

Feed Me talks straight to the sites you choose to follow:

- **No middleman proxies:** Feeds, full articles, images, site icons, and podcast episodes are fetched directly by native code (`NativeFetch.swift`, `ImageStore.swift`, `Downloads.swift`, `AudioEngine.swift`). Nothing is routed through a third-party proxy or feed-conversion service.
- **No third-party favicon service:** Site icons are discovered directly from each publisher's own site (`findIcon`), shrunk locally to ≤128 px PNGs in `ImageStore.swift`, and cached on-device.
- **Cookie-less native networking:** Native HTTP sessions (`NativeFetch`, `ImageStore`, `AudioEngine` artwork, `HAAuth`) use `.ephemeral` configurations with cookies disabled (`httpShouldSetCookies = false`, `httpCookieAcceptPolicy = .never`) and `urlCache = nil`; background episode downloads disable cookies too, and `AVPlayer` streams remote media with `AVURLAssetHTTPCookiesKey: []`. (Uncached inline article images or third-party embeds rendered directly inside WebKit use WebKit's standard networking, with `referrerpolicy="no-referrer"`.)
- **HTTPS-only to the internet:** `Info.plist` has no App Transport Security internet exception. Legacy `http://` URLs in feeds, images, redirects, and enclosures are upgraded to `https://` (`HTTPS.swift` and `toHttps()`/`httpsHtml()`); sites without working HTTPS fail with a clear explanation instead of silently downgrading.

---

## 4. Local-first storage and lossless exit

Your reading life lives on your iPhone, in open formats you can take with you at any time:

- **On-device storage:** Subscriptions, articles, read/unread state, stars, playback positions, offline full articles, cached pictures, and downloaded episodes live inside the app (`localStorage`, `IndexedDB`, and `Application Support`, excluded from iCloud backup for regenerated caches). Widgets and "Add to Feed Me" share only a small on-device summary through the app's own App Group (`SharedStore.swift`), with Lock Screen titles marked `.privacySensitive()`. Deleting the app deletes all of it.
- **Open standards in and out:** Feed Me reads standard RSS, Atom, and JSON Feed, imports OPML (including Overcast history), and exports your full subscription list as standard OPML 2.0 in one tap. Leaving Feed Me costs nothing.

---

## 5. Sync on *your* hardware, strictly scoped

Cross-device sync is entirely optional — Feed Me works indefinitely with no server at all. If you already run [Home Assistant](https://www.home-assistant.io/) on your own hardware, you can sign in to keep subscriptions and starred articles in step across your devices:

- **Your server, your rules:** Subscriptions and stars are stored in your own Home Assistant user profile (`frontend/get_user_data` / `frontend/set_user_data`, key `feed_me`); admins can also share an optional starter feed list for new household accounts under `frontend/get_system_data` / `frontend/set_system_data` (same `feed_me` key). Read state, settings, playback positions, and cached articles stay on each device.
- **Standard, minimal auth:** Sign-in uses Home Assistant's OAuth flow with random `state` and PKCE S256 in `ASWebAuthenticationSession` (`prefersEphemeralWebBrowserSession = true`; `Auth.swift`). Refresh tokens live in the iOS Keychain (`kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly`) and are revoked on sign-out.
- **Strictly sync-only:** The app exposes no Home Assistant REST bridge and never creates integrations, reads home entities, or calls Home Assistant services. Signing in gives Feed Me sync — nothing else.

---

## 6. Treating untrusted feeds as untrusted input

Sovereignty also means protecting your device from hostile content in public feeds:

- **Strict allowlist sanitization:** Every article body passes through `sanitize()`, which drops active and legacy/rawtext elements (`script`, `style`, `svg`, `math`, `form`, `object`, `embed`, `noembed`, `noframes`, `xmp`, `plaintext`, etc.), strips unrecognized attributes and known tracking pixels, enforces `http(s)` (and `mailto:` on `<a href>` only) via `safeUrl()` across links, images, `srcset`, enclosures, and synced data, and rewrites YouTube article embeds to `youtube-nocookie.com`.
- **Nonce-locked Content Security Policy:** `AppScheme.swift` serves the bundled interface with a fresh random nonce per load (`script-src 'nonce-…'`, no `'unsafe-inline'` for scripts), `object-src 'none'`, `base-uri 'none'`, `form-action 'none'`, `frame-ancestors 'none'`, `frame-src` restricted to explicit embed origins, and `connect-src` restricted to `'self'` plus only your configured Home Assistant WebSocket origin (if connected).
- **Tight native boundaries:** The native bridge (`WebViewController.swift`) accepts calls only from Feed Me's own main frame (`isFeedMe`), its handlers (`BridgeHandlers.swift`) validate `http(s)` schemes on every URL argument, opens external links in `SFSafariViewController` (or `mailto:` only — never arbitrary app URL schemes), restricts `WKDownload` to main-frame responses with sanitized filenames, and serves offline images only by exact 32-hex filenames (`ImageStore.swift`).

---

## 7. Honest boundaries: every external host the app can contact

Real data sovereignty means stating plainly where external hosts are still involved, and why:

| Destination | When it's contacted | Why & how it's minimized |
| --- | --- | --- |
| **Publishers you subscribe to** | Refreshing feeds, reading articles, loading images/icons, playing/downloading podcasts; and (when offline saving is on) pre-fetching recent unread teaser articles and their first few pictures | Native fetches, downloads, and media streams send no cookies; article images use `referrerpolicy="no-referrer"`. Publishers see your IP address, as with any browser. |
| **GitHub Pages (`paulgibeault.github.io/feed-me/`)** | (1) Playing a YouTube video (`yt.html`); (2) Once per Home Assistant sign-in (`client_id` metadata page) | Static HTML hosted by GitHub Pages — no backend, no cookies, no storage. `yt.html` exists only because YouTube refuses playback inside a custom-scheme (`feedme-app://`) page (error 153) and relays messages only with `feedme-app://app`. For offline/private HA setups, `<ha>/local/feed-me/` works as the fallback `client_id` once you copy `site/index.html` into HA's `/config/www/feed-me/` (see `ios/README.md`). |
| **YouTube (`youtube-nocookie.com`, `i.ytimg.com`, `youtube.com/oembed`)** | Opening a YouTube feed item or an article that embeds one; pasting/sharing a YouTube video or channel link; or on-demand when pairing a podcast whose show notes or homepage link to YouTube | Uses Google's privacy-enhanced embed domain (`youtube-nocookie.com`); falls back to a thumbnail link when offline. The app never scrapes YouTube search or internal page data — only standard `<link rel="alternate">` feed autodiscovery on channel URLs and YouTube's public oEmbed endpoint when resolving video links. |
| **Other article embeds** | Opening an article that embeds Vimeo, SoundCloud, Spotify, or Twitch | Restricted to explicit `/embed/` allowlists inside sandboxed iframes; all other iframes are turned into plain links. |
| **Apple iTunes (`itunes.apple.com/lookup`, `/search`)** | Only when you search by name in Add Feed, paste/share an Apple Podcasts link, or explicitly open **Pair podcast…** / search in the Pair sheet | Sends only the podcast ID, user-entered search term, or show/episode metadata to Apple's public iTunes API to find candidate RSS feeds, then verifies them directly against the publishers' feeds. Nothing is sent in the background. |
| **Wikidata (`wikidata.org/w/api.php`)** | Only on-demand when you search by name in Add Feed, or as a fallback when you open **Pair YouTube…** on a podcast whose show notes and website don't link to YouTube | Sends only your search term (or show title/host when pairing) to Wikidata's public CC0 Action API to check `P2397` (YouTube channel ID) and `P856` (official website), then fetches the publisher's feed directly. |
| **Your Home Assistant** | Only if you explicitly enter its address and sign in | Your own server; strictly sync-only. |

---

## 8. Don't take our word for it — verify it

Every claim above can be checked directly against this repository:

```sh
# 1. Confirm zero third-party code dependencies in the iOS app
grep -rn "^import " ios/
grep -E "XCRemoteSwiftPackageReference|packageProductDependencies" ios/FeedMe.xcodeproj/project.pbxproj || echo "No external Swift packages"

# 2. Verify Release binary: no Debug/demo code, ATS local-only, privacy manifests clean
ios/scripts/check-release.sh

# 3. Verify iOS networking: HTTPS-only upgrades, direct fetching, local storage, nonce CSP
ios/scripts/selftest-sim.sh "iPhone 16 Pro"

# 4. Verify Home Assistant integration is strictly sync-only (no REST/todo/service calls)
AUTH_BYPASS=1 ios/scripts/authtest-sim.sh "iPhone 16 Pro"

# 5. Verify static support/privacy/player pages
python3 scripts/check-site.py
```

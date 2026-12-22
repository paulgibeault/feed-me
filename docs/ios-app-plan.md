# Feed Me for iOS: native app plan

> **Historical (2026-12-03).** This is the plan as written before the app was built, kept for its reasoning. Much of
> it no longer describes Feed Me: the app bundles its page (served as `feedme-app://app/`) instead of loading it from
> Home Assistant, so `deploy-ha.sh`, the service worker, the NGINX proxy and the one-time move of the HA-loaded data
> are gone. For how the app works now, see `ios/README.md`.

2026-12-03

## Summary

We will build a native iOS app for Feed Me: a podcast and feed reader whose audio, widgets and Siri actions are native, whose reading screens reuse today's web code, and whose AI features run on the household's Mac Studio (Ollama serving Qwen). It ships to the family over TestFlight first; the App Store is a later, separate decision.

The trigger is a platform limit, not a bug: iOS freezes a home-screen web app seconds after its audio pauses, so AirPods can pause a podcast but never resume it. Only a native app can hold the audio session and answer remote commands while locked.

**Goals**

- AirPods and lock screen play, pause, skip and resume work every time, including after long pauses.
- One web codebase keeps serving both the home-screen web app and the native app.
- AI features (catch-up briefings, transcripts, a library assistant) run on our own hardware, with no cloud AI service and no per-use cost.
- Every feature degrades cleanly when the Mac Studio or Home Assistant is unreachable.
- The app can later pass App Store review without a rewrite.

**Non-goals for now**

- Android, iPad-specific layouts, CarPlay.
- A general launcher for other web apps; Home View stays as it is.
- Rewriting the reading UI in SwiftUI.
- Paid features, accounts outside Home Assistant, or cloud-hosted models.

## Where Feed Me is today

Feed Me is one 3,454-line `index.html` plus a service worker, deployed by `deploy-ha.sh` to Home Assistant at `https://homeassistant.local/local/feed-me/` and installed on phones as a home-screen web app.

| Part | How it works now | What changes in the native app |
| --- | --- | --- |
| Hosting | Static files in `/config/www/feed-me`, served by HA behind the NGINX SSL add-on, private CA | Web code bundled in the app; HA serves only data |
| Feed fetching | Browser can't read feeds cross-origin, so `/local/feed-me/proxy/…` on NGINX fetches them (refuses LAN hosts) | Native code fetches feeds directly; no proxy needed in the app |
| Storage | Articles, read state, settings in IndexedDB and localStorage on each device | Same at first; native mirror added for widgets and background refresh |
| Accounts and sync | HA OAuth sign-in in the page; subscriptions and stars in the HA user profile (`frontend/set_user_data`, key `feed_me`) | Same data and API; sign-in moves to a native web-auth sheet |
| Podcasts | `<audio>` element; no Media Session handlers on Safari so AirPods toggle works | Native AVPlayer with full remote commands |
| Video | YouTube privacy-enhanced embeds; Play on TV via Home View hub | Unchanged |
| Home feed | `todo.home_feed` events polled every minute while open | Unchanged; later a widget and notifications |

The AirPods limit, as observed on 2026-12-02: a stem click paused the podcast, the lock screen controls then disappeared, a second click did nothing, and unlocking brought Feed Me back with the audio resuming. That fits iOS suspending the web app once audio stops; it has not yet been confirmed with a timed test.

## Product shape

The app is a podcast and feed reader that works on its own, with Home Assistant sync and home AI as optional layers. That one framing serves both audiences: family members get a better Feed Me, and a reviewer gets a complete app they can use without our servers.

**Three layers, each optional above the first**

1. **Standalone reader (always on).** Feeds and podcasts kept on the phone, native playback, offline episode downloads, widgets, Siri and Shortcuts. Works with no sign-in.
2. **Home Assistant (when signed in).** Subscriptions and stars sync per person, the Home feed, Play on TV.
3. **Home AI (when the Mac Studio is reachable).** Catch-up briefings, transcripts and chapters, the library assistant. If the phone supports Apple Intelligence, a smaller on-device fallback covers summaries when the Mac Studio is away.

**What a family member sees**

- The same Feed Me screens they know, opened from a real app icon.
- A native Now Playing bar and full-screen player; AirPods and the lock screen always work.
- A "Catch me up" button at the top of Today, and an Ask box in the reader.
- Settings gains a Home AI section showing whether the Mac Studio is connected.

**What a reviewer sees**

- On first launch: a short welcome, a few starter podcasts and feeds, and native playback within one tap.
- No sign-in wall. Sign-in and Home AI appear as optional settings, explained in the review notes.
- Named as "Feed Me"; the description may say "syncs with Home Assistant" but the name won't use that trademark.

## Architecture

A SwiftUI app hosts the existing `index.html` in a WKWebView and owns everything the web can't do well: audio, network fetches, inference, widgets and Siri. The web code learns one new thing, a `native` object it uses when present, so the same file still runs as a home-screen web app.

```mermaid
flowchart LR
  subgraph Phone["iPhone: Feed Me app"]
    Web["Web UI: bundled index.html<br/>lists, reader, settings"]
    Bridge["Bridge: window.native (versioned)"]
    Audio["Audio engine<br/>AVPlayer, remote commands, Now Playing"]
    Net["Network<br/>URLSession: feeds and pages, no proxy"]
    Auth["Auth<br/>HA sign-in, tokens in the Keychain"]
    Inf["Inference client<br/>Mac Studio first, on-device fallback"]
    Ext["Widgets and Siri<br/>read the shared store, run AI tasks"]
    Web --> Bridge
    Bridge --> Audio & Net & Auth & Inf
  end
  Audio --> AirPods["AirPods and lock screen"]
  Net --> Feeds["Feeds and podcasts on the internet"]
  Auth --> HA["Home Assistant<br/>sign-in, sync, Home feed"]
  Inf --> Mac["Mac Studio<br/>Caddy checks the HA token<br/>Ollama + Qwen on localhost only"]
  Mac -- checks token --> HA
```

Each native component has one outside partner; the Mac Studio's proxy asks Home Assistant whether a token is valid before Ollama sees the request.

**Components**

- **App shell (SwiftUI).** Launches the web view, the native player bar, settings for Home AI, and handles deep links (`feedme://`).
- **Web UI (`index.html`).** M1 loaded the page Home Assistant serves. Since M2 the page is bundled in the app and served through a custom scheme handler (`feedme-app://app/`), copied from the same `index.html` at build time; `deploy-ha.sh` updates the web app only. Required for App Store review (no downloaded code; works without the house).
- **Bridge.** JavaScript calls `window.native.<method>(args)`, which posts to a `WKScriptMessageHandlerWithReply` and returns a Promise. Native pushes events back with `evaluateJavaScript` into `window.native.on(event, fn)` listeners.
- **Audio engine.** `AVPlayer` with `AVAudioSession` category `.playback` and the background-audio mode; `MPRemoteCommandCenter` for play, pause, toggle, skip and scrub; `MPNowPlayingInfoCenter` for the lock screen.
- **Network.** `URLSession` fetches feeds and full-article pages directly; it trusts the household's private CA when the device has it installed, same as Safari today.
- **Inference client.** Talks to Ollama on the Mac Studio, with the on-device model as fallback (see Local inference).
- **Shared store (App Group).** A small SQLite file the app writes and widgets and Siri intents read: now playing, unread counts, the latest briefing.
- **Extensions.** WidgetKit widgets, App Intents for Siri and Shortcuts, later a Live Activity for the playing episode.

**Bridge contract (v1)**

| Method or event | Direction | Purpose |
| --- | --- | --- |
| `native.info()` | web → native | App version, bridge version, capabilities list |
| `native.fetch(url, opts)` | web → native | Fetch a feed or page without CORS; returns status, headers, text |
| `native.audio.load({id, url, title, feed, art, at})` | web → native | Start or cue an episode |
| `native.audio.play() / pause() / seek(t) / rate(r)` | web → native | Player controls |
| `audio.state` | native → web | Playing, paused, position, duration, ended, error; every second while playing |
| `native.ai.capabilities()` | web → native | Which providers are reachable and which models are loaded |
| `native.ai.run({task, input, stream})` | web → native | Run a named AI task (summarize, briefing, ask); streams tokens |
| `ai.token` / `ai.done` | native → web | Streamed output and final result |
| `native.store.put(key, value)` | web → native | Publish snapshots for widgets and Siri |
| `native.auth.signIn()` | web → native | Run HA sign-in in a native web-auth sheet; returns the code |
| `intent.run` | native → web | Siri or a widget asks the web code to do something (open article, play latest) |

Rules for the bridge:

- The web code checks `native.info().capabilities` and falls back to today's behaviour for anything missing.
- Native only answers messages from the bundled origin; pages opened from articles never see `window.native`.
- Every method is versioned; breaking changes bump the bridge version and the web code keeps the old path until all installed builds update.

**Data ownership.** The web code keeps owning feeds, articles and read state in IndexedDB for milestones 1 to 3. Native receives snapshots through `native.store.put` for widgets and Siri. Moving feed storage and refresh into native, which background refresh and new-episode alerts need, is a later decision once the bridge has proven itself.

## Local inference on the Mac Studio

The app sends AI requests to the Mac Studio's Ollama through a small authenticating proxy on the same machine, using each person's Home Assistant sign-in as the key. Ollama itself has no authentication, so it stays bound to the Mac Studio and is never reachable directly from the network.

**Request path**

1. The app calls `https://mac-studio.local:8443/ollama/api/chat` (name to confirm) with the user's HA access token as a Bearer token.
2. Caddy on the Mac Studio terminates TLS with a certificate from the household's private CA, the same CA the phones already trust for Home Assistant.
3. Caddy's `forward_auth` checks the token by calling Home Assistant's `GET /api/`. A 200 means a valid, current HA user; anything else is refused with 401.
4. Allowed requests are passed to Ollama on `127.0.0.1:11434`. Responses stream back unchanged.

This gives per-person access without a new secret to hand out: signing out of HA, or deleting an HA user, cuts off AI access too. Phones that aren't signed in to HA get only the on-device fallback.

**Mac Studio setup**

- Ollama stays on its default `127.0.0.1:11434`; don't set `OLLAMA_HOST=0.0.0.0`.
- Set `OLLAMA_KEEP_ALIVE` long enough (for example 30m) that the Qwen model stays loaded through a listening session, and `OLLAMA_NUM_PARALLEL` to at least 2 so two family members aren't queued behind each other.
- Caddy runs as a launchd service with a TLS certificate for the Mac Studio's name, issued from the private CA.
- The Mac Studio needs a stable LAN address or a reliable `.local` name; a DHCP reservation on the router is the simple fix.
- Energy settings: prevent sleep while on power, or requests fail until someone wakes it.

**Reaching it away from home.** At home the phone talks to the Mac Studio over Wi-Fi. Away, there are three options; the recommendation depends on how Home Assistant is reached away today, which is an open question.

| Option | How | Pros | Cons |
| --- | --- | --- | --- |
| Home only | AI features say "available at home" when away | Nothing exposed; zero setup | No briefings on the commute unless prepared before leaving |
| Tailscale | Tailscale on the Mac Studio and each phone | Encrypted, nothing opened on the router, works anywhere | Each family member installs it and keeps the VPN on |
| Same route as Home Assistant | If HA is already reachable from outside, put the proxy behind that same entry point | One address for everything | Exposes the AI proxy to the internet, guarded only by HA tokens |

Recommendation: start home-only, and pre-compute briefings so the useful output is already on the phone before leaving (see AI features). Add Tailscale if away-from-home asking turns out to matter.

**API usage**

- `POST /api/chat` for everything conversational. Uses `messages`, `tools` (function definitions the model may call), `format` (a JSON schema when we need structured output, such as a briefing with sections), `stream: true` (newline-delimited JSON chunks), and `options.num_ctx` set explicitly per task, since Ollama's default context is smaller than a long article.
- `think: false` for quick tasks (tagging, routing) and `true` for the assistant and briefings, if the installed Qwen model supports thinking.
- `GET /api/tags` and `GET /api/ps` for the health check and the Settings screen: which models are installed and loaded.
- `POST /api/embed` with a small embedding model (to pick) for semantic search across articles and transcripts, later.

**Provider abstraction in the app**

Native code defines one `InferenceProvider` protocol: capabilities (context size, tool calling, structured output) and a `chat(messages, tools, schema)` method that returns a stream of tokens, tool calls and a final result. Two implementations at first:

- `OllamaProvider`: the Mac Studio, the default whenever reachable.
- `OnDeviceProvider`: Apple's on-device model, on iPhones that support Apple Intelligence; used for short summaries and tagging when the Mac Studio is unreachable.

A router picks the provider per task. Each task declares what it needs; for example, a briefing needs a large context and is refused on-device, while a one-article summary can run on either. Reachability is checked with `GET /api/tags` on a 1.5 s timeout, cached for 60 s and rechecked on network changes.

**Privacy.** Article text, questions and transcripts go only to the Mac Studio in the house (or stay on the phone). Ollama doesn't log prompts unless debug logging is turned on; keep it off. Nothing is sent to a cloud AI service.

## AI features and agent design

AI features are built as named tasks with fixed prompts, schemas and tools, run by native code; the web UI only asks for a task and shows the result. This keeps prompts versioned in one place, lets Siri and widgets run the same tasks without the web view, and makes model swaps a configuration change.

**Features, in build order**

| Feature | What the user gets | Runs on | Notes |
| --- | --- | --- | --- |
| Summarize | A 3-bullet summary at the top of any article or episode's show notes | Mac Studio, or on-device for short text | Cached per article; shared nowhere |
| Catch me up | A briefing of what's new since you last looked, grouped by topic, each line linking to its article; can be read aloud | Mac Studio | Pre-computed when the app is opened on home Wi-Fi, so it's ready for the commute |
| Ask | Questions about the article in front of you or your library: "What did Wired say about this?" | Mac Studio | Uses the tools below; answers cite articles |
| Library assistant | Requests that act: "Queue 30 minutes of episodes for my drive", "Star anything about the school district" | Mac Studio | Actions that change things need a tap to confirm |
| Transcripts and chapters | Searchable transcripts, chapters, jump to a topic, skip the intro | Mac Studio transcription service | Needs speech-to-text, which Ollama doesn't do |
| Triage | Duplicate stories from different feeds grouped; likely favourites first | Mac Studio, later embeddings | Learns only from this person's own reading |

**Agent loop (Ask and Library assistant)**

1. Native builds the request: a system prompt for the task, the user's question, the current article if any, and the tool definitions.
2. Ollama returns either an answer or tool calls. Native runs each tool call against the local library through the bridge and appends the results.
3. Repeat until the model answers, with a hard limit of 6 steps and 60 s, after which the user sees what was found so far.
4. Tools that change things (queue, star, mark read) return a proposed change; the app shows it with Confirm and Cancel instead of applying it directly.

**Tools, v1**

| Tool | Arguments | Returns | Changes data? |
| --- | --- | --- | --- |
| `search_articles` | text, feed, date range, unread only | Up to 20 matches: id, title, feed, date, snippet | No |
| `get_article` | id | Title, feed, date, full text (trimmed to fit) | No |
| `list_feeds` | folder | Feeds with unread counts | No |
| `list_episodes` | feed, unplayed only, max length | Episodes with duration and progress | No |
| `queue_episodes` | episode ids | Proposed queue for confirmation | Yes, after confirm |
| `star_articles` / `mark_read` | article ids | Proposed change for confirmation | Yes, after confirm |
| `play` | episode id, position | Starts playback | Yes, user asked directly |

Tools run against the web code's IndexedDB via the bridge in milestones 3 and 4; if feed storage moves into native later, they move with it.

**Guardrails**

- Article text is untrusted: it's wrapped as quoted data in prompts, and instructions found inside articles are not followed. Data-changing tools always need the user's confirmation, so a hostile article can't star, queue or mark anything by itself.
- No tool reaches outside Feed Me: no web browsing, no Home Assistant service calls, no messages.
- Answers must cite the articles they draw on; uncited claims are shown as the model's own words.
- Long inputs are cut to the task's context budget with a visible "based on the first part of this article" note.

**Transcripts need a second service.** Ollama doesn't do speech-to-text. Options are a Whisper-based service on the Mac Studio (fast, and one transcript per episode serves the whole family) or Apple's on-device speech recognition on each phone (no server, but slow and battery-heavy for hour-long episodes). Recommendation: a small transcription service on the Mac Studio behind the same proxy, caching transcripts by episode URL. It's the last AI milestone, so the choice can wait.

## Sign-in, data and sync

The native app keeps today's account model unchanged: each person signs in with their own HA account, and their subscriptions and stars live in their HA profile under `feed_me`. What changes is who holds the token: native code does, so the audio engine, the AI proxy, widgets and Siri can all use it.

**Sign-in flow**

1. The web code calls `native.auth.signIn()`.
2. Native opens `ASWebAuthenticationSession` at HA's `/auth/authorize`, with `client_id` = `https://paulgibeault.github.io/feed-me/` and `redirect_uri` = `feedme://auth-callback` (PKCE S256).
3. HA only accepts a redirect to a different scheme if the `client_id` page declares it (`<link rel="redirect_uri" href="feedme://auth-callback">`), which HA's server fetches itself: first 10 kB, TLS verified against HA's own trust store. A public page works for any HA with internet access; the HA-served `index.html` declares it too, but HA can't verify its own address when that has a household private-CA certificate, so it's only a fallback (used when the phone can't see the public page).
4. Native exchanges the code at `/auth/token`, stores the refresh token in the Keychain (shared with the widget extension through a Keychain access group), and refreshes the access token before its 30-minute expiry.
5. The web code gets a current access token from `native.auth.token()` for its WebSocket calls (`frontend/get_user_data`, `set_user_data`, the Home feed). The AI proxy gets the same token.

Signing out clears the Keychain entry and tells the web code, which already handles "signed out".

**Home View hand-over.** Decision 0008's sign-in hand-over from the Home View Apps tile applies to the web app only. The native app signs in once by itself; the Apps tile can open it with a `feedme://` link instead of the web URL when the app is installed.

**Moving from the web app to the native app**

- Subscriptions and stars arrive by sync on first sign-in, as on any new device.
- Read state, settings and the article cache are device-local today, so they start fresh in the app. On first launch the app offers "Mark everything older than today as read" so the lists don't fill with old unread items.
- Podcast positions are stored on the article, which is device-local, so in-progress episodes restart unless we add positions to sync. Open question: sync positions for in-progress episodes (a few dozen small entries) in the same profile key.
- The home-screen web app keeps working; people can switch at their own pace.

**Private CA.** The phones already trust the household CA for Home Assistant. `URLSession` and `WKWebView` both honour a user-installed root once full trust is enabled in Settings, so the app needs no certificate code. The Mac Studio proxy's certificate comes from the same CA.

**Sync without Home Assistant (iCloud, off by default).** Each person's subscriptions and stars can sync through their own Apple ID with CloudKit's private database, instead of their HA profile. It works anywhere without exposing HA, but the data sits in Apple's cloud and the web app can't see it, so it's opt-in per phone and Home Assistant stays the default. It uses the same merge rules as HA sync (by time per feed and per star, removals as dated markers). **Needs the paid Apple Developer Program:** free personal teams can't use iCloud.

## Distribution

Ship to the family through TestFlight internal testing, which needs no App Review; decide on the App Store only after the app has been in daily use for a while. The step-by-step runbook (enrollment, app record, API key, `ios/scripts/testflight.sh`, testers, the 90-day routine, and the later App Store checklist with draft listing copy) is `docs/app-store.md`.

| Route | Review | Who can install | Build lifetime | Use it for |
| --- | --- | --- | --- | --- |
| TestFlight internal | None | Up to 100 people added to the developer team in App Store Connect | 90 days per build | The family, from milestone 1 |
| TestFlight external | Light beta review of the first build | Anyone with the invite link or email, up to 10,000 | 90 days per build | Friends, if wanted |
| Unlisted App Store | Full review | Anyone with the direct link | Permanent | A limited audience without a public listing |
| Public App Store | Full review | Everyone | Permanent | Only if we decide to publish |

**Needs**

- An Apple Developer Program membership ($99 a year), the Mac with Xcode, and an App Store Connect record for the app.
- Each family member gets an App Store Connect user with a role that allows TestFlight access, then installs the TestFlight app.
- Capabilities in the app ID: background audio, App Groups, Keychain sharing, Siri. CarPlay would need a separate request to Apple, out of scope.
- A new build at least every 90 days, even with no changes, or installed builds stop opening.

**If we go for App Store review later**

- The standalone layer must be complete without HA or the Mac Studio: starter podcasts, native playback, downloads, widgets.
- Review notes explain the optional HA sign-in and Home AI, with a short screen recording; reviewers can't reach the house.
- Web code stays bundled; remote updates are limited to content and fixes, not new features.
- A privacy policy page and App Privacy answers: no data collected by us; sync goes to the user's own server. Drafted: `site/privacy.html`, `ios/FeedMe/PrivacyInfo.xcprivacy`.
- The reviewer's AI path is on-device: on an Apple Intelligence phone, summaries work without the Mac Studio.

## Milestones

Seven milestones, each shippable to the family over TestFlight on its own; the AirPods fix lands in milestone 1 and AI starts in milestone 3. No dates yet: each milestone is sized after the one before it ships. The Xcode project lives in an `ios/` folder in this repo, so a bridge change and the web code that uses it land in the same pull request.

### M0. Confirm and prepare

- [ ] Timed AirPods test on the web app: resume within 2 s of pausing, and after 30 s, both locked
- [x] Apple Developer Program membership and App Store Connect app record. Enrolled as an individual (`WM4T3HKW3U` upgraded in place; `FEEDME_EXTENSIONS = YES` in `ios/Config/Base.xcconfig`), App Store Connect app **Feed Me Reader** (`dev.garage.feedme`) created, and `site/` published on GitHub Pages. Steps in `docs/app-store.md`.
- [ ] Record the Mac Studio facts: Qwen model name and size, Ollama version, memory, LAN name
- [ ] Answer how Home Assistant is reached away from home today

### M1. Native shell and audio

The app opens the bundled Feed Me, and podcasts play through native audio.

- [x] The app loads the HA-hosted `index.html` (bundling deferred, see Architecture); the same file still works unchanged outside the app
- [x] Bridge v1 (`window.native`, `audio.*`); web player uses it when present, `<audio>` otherwise (simulator self-test and WebKit/Chromium regression pass)
- [ ] Locked phone: AirPods pause, then resume after 10 minutes, five times in a row
- [ ] Lock screen shows title, artwork, position, 15 s back and 30 s forward, and stays after pausing
- [ ] Position saved on pause and restored after the app is force-quit
- [ ] Installed on every family phone through TestFlight

### M2. Home Assistant becomes optional

Decided 2026-12-05: the app reads, adds, refreshes and downloads on its own; Home Assistant stays for per-person sync, the Home feed, Play on TV and starter feeds, all optional. The web app keeps using HA as today.

- [x] `native.fetch` (URLSession) is the first route inside the app; feeds and Full article work with the proxy turned off. No ATS exception: `http://` feeds, pictures and episodes are fetched over https (`HTTPS.swift`, `toHttps()` in the page); only local-network names may use plain http (`NSAllowsLocalNetworking`).
- [x] Offline episode downloads: Download button beside Play (app only), background session, playback from the file, the file removed once the episode is played
- [x] Auto-download (newest N unplayed per podcast, Wi-Fi only, within a space limit) and clean-up (played, stale, orphaned, over the limit); recent teaser articles saved in full with pictures (app-side picture store, `feedme-img://`) for offline reading. Settings → Offline, app only.
- [x] Native HA sign-in through `ASWebAuthenticationSession`; tokens in the Keychain, refreshed by native (`Auth.swift`; client_id `https://paulgibeault.github.io/feed-me/`, see ios/README.md; adopts the web app's `feedme.ha` sign-in)
- [x] `index.html` on HA declares the `feedme://auth-callback` redirect (in the first 10 kB, which is all HA reads; live once deployed)
- [x] Page bundled in the app (custom scheme `feedme-app://app/`, copied from `index.html` at build time); the app starts with no HA at all
- [x] One-time migration of read state, settings and cached articles from the HA-origin storage to the bundled origin (no network; simulator self-test)
- [x] Sync setting: Home Assistant (default), iCloud (off by default), or none on this phone — Home Assistant or none ("Don't sync on this phone") done; iCloud deferred
- [x] Subscriptions and stars sync in the app exactly as in the web app (the app's WebSocket uses the app's token; a phone that started without HA on the built-in list takes the account's feeds instead of adding the list to it)
- [x] First-launch offer to mark older articles read

### M3. Home AI plumbing and Summarize

- [ ] Caddy on the Mac Studio: private-CA certificate, `forward_auth` against HA, Ollama on localhost only
- [ ] A request without a valid HA token gets 401; a signed-out phone can't reach Ollama
- [ ] `OllamaProvider`, `OnDeviceProvider`, router and reachability check
- [ ] Settings shows Home AI status: connected, model loaded, or why not
- [ ] Summarize on any article, streaming, cached; on-device fallback on supported phones

### M4. Catch me up, Siri and widgets

- [ ] Briefing task with a JSON schema: topics, lines, article links
- [ ] Pre-computed when the app is opened on home Wi-Fi; shows its age
- [ ] Read aloud through the native audio engine, so AirPods control it like an episode
- [x] App Intents without the briefing: Resume Podcast, Play Latest Episode, Pause, Open List, Add Feed, with Siri
      phrases; `feedme://` links; "Add to Feed Me" in the share sheet (`ios/FeedMe/Shortcuts.swift`)
- [ ] App Intents: "Catch me up", "What's new in Feed Me"
- [x] Widgets: Listening (now playing or the newest episode, play/pause) and Unread (count, newest headlines). They
      and the share extension need the App Group, so the paid team (`FEEDME_EXTENSIONS`, `ios/README.md`)
- [ ] Widgets: the briefing's first line

### M5. Ask and the library assistant

- [ ] Tools from the v1 table, run through the bridge
- [ ] Confirm sheet for every data-changing tool
- [ ] Step and time limits, citations, untrusted-text handling
- [ ] Test set of 20 household questions with expected outcomes, rerun on every model change

### M6. Transcripts and chapters (optional)

- [ ] Transcription service on the Mac Studio behind the same proxy, cached by episode URL
- [ ] Transcript view with tap-to-seek, chapters, search inside episodes

After M4, decide two things: whether feed storage and refresh move into native (needed for background refresh and new-episode alerts), and whether to pursue App Store review.

## Decisions, open questions and risks

**Decisions to confirm before M1**

| Decision | Recommendation | Why |
| --- | --- | --- |
| Hybrid app or full native rewrite | Hybrid: native shell, bundled web UI | Keeps one UI codebase; native only where the web falls short |
| Where the Xcode project lives | `ios/` in this repo | Bridge and web changes ship together |
| How the app reaches Ollama | Caddy proxy on the Mac Studio, HA token checked by `forward_auth` | Per-person access, no new secrets, Ollama never exposed |
| AI away from home | Home only at first, briefings pre-computed | Nothing exposed; add Tailscale if needed |
| Where AI logic runs | Native tasks with fixed prompts; web asks by task name | Siri and widgets can use the same tasks |
| Distribution | TestFlight internal | No review, up to 100 people. Until there's a paid developer account, `ios/scripts/install-device.sh` installs directly; free-team installs expire after 7 days. Then `ios/scripts/testflight.sh` uploads (`docs/app-store.md`) |
| Home Assistant's role in the app | Optional: sync, Home feed, Play on TV; the app fetches, reads and downloads on its own | Feeds refresh away from home; the web app is unchanged |
| Sync without HA | iCloud (CloudKit), off by default, per phone; needs the paid developer account | Works anywhere; Apple's cloud only for those who opt in |
| Soft-pause fix in the web app | Skip it if M1 starts soon | Native audio replaces it; build it only if the app is months away |

**Open questions**

- Which Qwen model and size is installed, and how much memory does the Mac Studio have? This sets the context budget and whether two people can use it at once.
- How is Home Assistant reached away from home today, if at all?
- Should podcast positions sync across devices, now that people will move between the web app and the app?
- Does Caddy's `forward_auth` to HA's `/api/` hold up in practice (latency, token refresh), or is a small dedicated auth check needed?
- Which embedding model, if any, for semantic search?
- Does anyone in the family use an iPhone without Apple Intelligence? They get no on-device fallback.

**Risks**

| Risk | Effect | Mitigation |
| --- | --- | --- |
| Mac Studio asleep, off or busy | AI features fail or are slow | Reachability check, clear status, pre-computed briefings, on-device fallback |
| Two players (web `<audio>` and native) both active | Double audio, confused controls | Web stops using `<audio>` entirely when `native.audio` exists |
| Prompt injection from article text | Assistant tries to act on hostile instructions | Text quoted as data; every data-changing tool needs confirmation; no outside tools |
| Bridge drift between web and app builds | A deployed web change calls a method an older app lacks | Bundled web code; capability checks; versioned bridge |
| HA token handling moves to native | Sign-in regressions for existing users | Web app untouched; native sign-in tested on all family accounts in M2 |
| TestFlight builds expire after 90 days | App stops opening | Calendar reminder; rebuild monthly |
| Small model quality | Weak briefings or wrong tool calls | Fixed task prompts, JSON schemas, the 20-question test set, easy model swap |
| Scope growth | Months pass before the AirPods fix ships | M1 ships audio alone; AI starts only after the family uses M1 daily |

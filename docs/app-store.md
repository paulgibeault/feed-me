# Feed Me: TestFlight and App Store runbook

How to get Feed Me onto family phones through TestFlight, and later onto the App Store. Part 1 is needed
now. Part 2 is the App Store submission: a runnable pre-submission check, the release steps, every App Store
Connect answer, the listing copy, review notes and screenshots (see `ios-app-plan.md`, Distribution).

Nothing here is automatic: each step is done by the owner, in a browser or in Xcode.

## Part 1. TestFlight for the family

### 1. Enroll in the Apple Developer Program

- Go to <https://developer.apple.com/programs/enroll/> and enroll **as an individual** with your own Apple ID
  (two-factor authentication on, your legal name). It costs $99 a year.
- Approval usually takes a day or two. You get an email when the membership is active.
- Check the agreements: App Store Connect → Business (or Agreements, Tax, and Banking). The free-apps
  agreement must be accepted by you, the Account Holder. No bank or tax forms are needed for a free app.
- In Xcode → Settings → Accounts, select your Apple ID and click Download Manual Profiles (or just reopen
  Xcode). The paid team may have a **new team ID** or Apple may upgrade your existing team ID in place (10
  characters; shown at developer.apple.com → Account → Membership details). For this repo Apple upgraded
  `WM4T3HKW3U` in place.
- Ensure that paid team ID is in `ios/Config/Base.xcconfig` (`DEVELOPMENT_TEAM`) and **`FEEDME_EXTENSIONS = YES`**
  is set and committed. From then on both `install-device.sh` and `testflight.sh` sign with the paid team,
  development installs last a year instead of 7 days, and the Home Screen and Lock Screen widgets plus "Add to
  Feed Me" in the share sheet share data with the app through the App Group `group.dev.garage.feedme`. Run
  `ios/scripts/install-device.sh` once with Xcode signed in to the paid account: automatic signing registers the
  extensions' App IDs (`dev.garage.feedme.widgets`, `dev.garage.feedme.share`) and the App Group
  `group.dev.garage.feedme`, and adds the group to all three. If it says it can't, do step 2 first, then add them
  by hand: Identifiers → **+** → App Groups → `group.dev.garage.feedme`; then each of the three App IDs → App
  Groups → Configure → tick it. Check on the phone: long-press the Home Screen → Edit → Add Widget → Feed Me;
  and Safari → Share → Feed Me.

### 2. Register the bundle ID and create the app record

1. developer.apple.com → Certificates, Identifiers & Profiles → Identifiers → **+** → App IDs → App.
   Description "Feed Me", Bundle ID **Explicit** `dev.garage.feedme`. Capability: **App Groups** (for the widgets
   and the share extension; automatic signing usually adds it, step 1). Background audio is an Info.plist setting,
   and Siri and Shortcuts (App Intents) need no capability. The extensions' IDs (`.widgets`, `.share`) belong to the
   same app record; App Store Connect needs nothing more for them. Later: iCloud, as the plan's milestones add it.
   - If Apple says the bundle ID is not available, the free personal team may still hold it. Try again after
     a few days, or choose another ID (for example `dev.garage.feedme.app`): set it in `Base.xcconfig`. A new
     bundle ID is a different app on the phone, so the old install and its downloads stay separate.
2. App Store Connect (<https://appstoreconnect.apple.com>) → Apps → **+** → New App:
   - Platform iOS; Name **Feed Me Reader** (registered; "Feed Me" and the earlier fallbacks were taken);
     Primary language English (U.S.); Bundle ID `dev.garage.feedme`; SKU `feedme-ios`; User access Full Access.
   - **The name must be unique on the whole App Store** (30 characters at most). The name under the icon on the
     phone stays "Feed Me" either way (`CFBundleDisplayName`). You can change the store name later, before the
     first public release.

### 3. Create an App Store Connect API key

The key lets `testflight.sh` sign and upload without an Xcode sign-in prompt. It is optional: without it the
script uses the Apple ID signed in to Xcode.

1. App Store Connect → Users and Access → Integrations → App Store Connect API → Team Keys. The first time,
   click Request Access and accept the terms.
2. Generate API Key: name "feedme-upload", access **App Manager**.
3. Download the `.p8` file. **It can be downloaded only once.** Keep it outside the repo:
   ```sh
   mkdir -p ~/.appstoreconnect/private_keys
   mv ~/Downloads/AuthKey_XXXXXXXXXX.p8 ~/.appstoreconnect/private_keys/
   chmod 600 ~/.appstoreconnect/private_keys/AuthKey_*.p8
   ```
4. Note the **Key ID** (in the list) and the **Issuer ID** (above the list).
5. Add to `~/.zshrc` (never commit these):
   ```sh
   export ASC_KEY_ID=XXXXXXXXXX
   export ASC_ISSUER_ID=xxxxxxxx-xxxx-xxxx-xxxx-xxxxxxxxxxxx
   export ASC_KEY_PATH=~/.appstoreconnect/private_keys/AuthKey_XXXXXXXXXX.p8
   ```
If the key leaks, revoke it on the same page and make a new one.

### 4. Upload a build

```sh
ios/scripts/testflight.sh --export-only   # optional first check: archive and export, no upload
ios/scripts/testflight.sh                 # archive, sign and upload
```

- The build number is the time now (`YYYYMMDDHHMM`), so every upload is unique. The version is
  `MARKETING_VERSION` in `ios/Config/Base.xcconfig` (1.0).
- Export compliance is answered in the app (`ITSAppUsesNonExemptEncryption = NO`: only Apple's HTTPS),
  so builds don't wait on the encryption question.
- The build appears in App Store Connect → Feed Me Reader → TestFlight as "Processing" for 5 to 30 minutes, then
  "Ready to Test". Apple emails you when it's ready.
- Archives and logs stay in `ios/build/testflight/<build>/` (git-ignored).

### 5. Add the family as testers

Internal testing needs no review and allows up to 100 people. Each tester must be a user of your App Store
Connect team.

1. App Store Connect → Users and Access → **+**. Their name and the email of their Apple ID. Role
   **Marketing**: internal testers need Admin, App Manager, Developer or Marketing, and Marketing can't
   upload or remove builds. Under Apps, give access to Feed Me Reader only.
2. They accept the email invitation (once).
3. Feed Me Reader → TestFlight → Internal Testing → **+** → group "Family". Add the users. Turn on **Automatic
   distribution** so every new build reaches them without another step.
4. On each phone: install **TestFlight** from the App Store, open the invite email on the phone (or open
   TestFlight while signed in with the same Apple ID), then Install. Turn on Automatic Updates in TestFlight.

Someone who can't be an App Store Connect user (for example a child's Apple ID) can join an **external**
group instead: Feed Me Reader → TestFlight → External Testing → **+**, add their email or share a public link. The
first build sent to an external group goes through a short Beta App Review (usually a day), and needs a beta
description and a feedback email under Test Information.

### 6. Keep it working: the 90-day rule

- Every TestFlight build stops opening **90 days after upload**. TestFlight shows the days left.
- Routine: run `ios/scripts/testflight.sh` at least once a month, even with no changes. Set a monthly
  calendar reminder.
- The Developer Program membership renews yearly. If it lapses, TestFlight builds stop working.
- After a version is released on the App Store, raise `MARKETING_VERSION` (1.0 → 1.1) before the next upload.

### Enrollment status

| Step | Status |
| --- | --- |
| Paid team ID in `Base.xcconfig` | Done (`WM4T3HKW3U` upgraded in place) |
| App ID and App Store Connect record | Done (`dev.garage.feedme`, **Feed Me Reader**) |
| Widgets and "Add to Feed Me" (`FEEDME_EXTENSIONS = YES`: the App Group) | Done (`group.dev.garage.feedme` registered via `install-device.sh`) |
| API key (`ASC_*` env vars) | Optional (not yet created; Xcode signed-in account works) |
| `testflight.sh` upload | Ready |
| iCloud sync | Future milestone |

For forks using a free personal team (set `DEVELOPMENT_TEAM`, `FEEDME_BUNDLE_ID`, and `FEEDME_EXTENSIONS = NO` in
`ios/Config/Local.xcconfig`): `install-device.sh` (7-day installs), simulator builds (with the widgets and share
extension: the simulator needs no provisioning), Siri, Shortcuts and `feedme://` links on the phone all work without
enrollment.

## Publishing the support site

The `site/` folder is the support page, privacy policy and YouTube player page for <https://paulgibeault.github.io/feed-me/>.
It is **needed before the app's Home Assistant sign-in works**: Home Assistant fetches that page as the app's
OAuth `client_id` and reads `<link rel="redirect_uri" href="feedme://auth-callback">` from it. Your Home
Assistant must be able to reach github.io.

The repo is public, and GitHub Pages serves the `gh-pages` branch, whose root is `site/`. To publish a change to
`site/`, commit it and run `site/publish.sh`. It publishes the committed `site/` of the current checkout. Check that
`curl -s https://paulgibeault.github.io/feed-me/ | grep redirect_uri` prints the link.

## Part 2. App Store submission

Only after the app has been in daily use and the plan's "If we go for App Store review later" items are done
(bundled web code, native sign-in, the standalone layer, https-only networking: all in place), and after enrolling
(Part 1). Every answer below was checked against the code on the `store-listing` branch (December 2026); if the app
changes, re-check the ones it touches. Apple renames fields now and then: the meaning is what matters.

### 1. Pre-submission verification (runnable)

Commit, then **run `ios/scripts/release-gate.sh`** from the repo root. It runs the site and listing checks, every
web check (`npm run check:dedup`, `check:extract`, `check:sanitize`, `check:parse`, `check:storage`, `check:sync`,
`check:home`), `check-release.sh`, `selftest-sim.sh`, `uitest-sim.sh` and `authtest-sim.sh`, stops at the first
failure and ends with a summary: `release gate: all passed` is the pass line, anything else is a stop. It uses the
iPhone 16 Pro Max simulator unless given another (`release-gate.sh "iPhone 16 Pro"`; `SIM`, `WORK` and the port
variables are in its header); `--quick` runs only the JS and Python checks. `ios/scripts/testflight.sh` runs the gate
itself before archiving and won't upload from a checkout with uncommitted changes. The gate is local: there is no CI.
The gate needs no internet: in the simulator the app reaches only loopback addresses (`FeedMe/OfflineGuard.swift`;
`selftest-sim.sh` prints how many requests off the machine it refused), and the web checks block outside requests.

Then run the rest by hand, which the gate doesn't cover (it needs live feeds, or a person to look). The table also says
what each of the gate's own steps prints when it passes.

| Command | Expect |
| --- | --- |
| `ios/scripts/selftest-sim.sh "iPhone 16 Pro Max"` | `SELFTEST done`, `bundle checks: all passed`, `native checks: all passed`, exit 0 (audio, storage, the data move, Siri and Shortcuts intents, `feedme://` links, the share extension's hand-off, widget entries; the http-to-https upgrade, redirects and saved pictures against its own servers) |
| `NETWORK=1 ios/scripts/selftest-sim.sh "iPhone 16 Pro Max"` | the internet smoke test, not in the gate: `audio self-test checks: all passed` (NPR through the app, the starter feeds and the old http feeds over https, httpbin's redirect and pictures, httpforever refused plainly, an acast episode played and downloaded over https), `YouTube checks (network): all passed` (the player through `yt.html` on GitHub Pages, and an article's own iframe), exit 0. A `WARN (network)` line names a third-party feed that is down or rate-limiting (gamespot's 404, idahopress's 429): look, but it doesn't fail the run |
| `EXTENSIONS=NO ios/scripts/nativetest-sim.sh "iPhone 16 Pro Max"` | `native checks: all passed` (the build without the App Group still works) |
| `ios/scripts/authtest-sim.sh "iPhone 16 Pro Max"` | `SELFTEST-AUTH done`, `client_id checks: all passed` |
| `ios/scripts/uitest-sim.sh "iPhone 16 Pro Max"` | the `UITEST` lines and exit 0: Xcode's accessibility audit passes on every screen, at the default and the largest text size |
| `CHECKS=1 ios/scripts/tour-sim.sh "iPhone 16 Pro Max"` | a `SELFTEST appcheck {…}` line with `"ytBar":true`, `"viaWithRss2json":"app"`, `"rss2jsonInPage":false`, `"haStarterTopics":true` and the Substack profile refused; then look at the screenshots it lists |
| `ios/scripts/check-release.sh` | `release checks: all passed`, built with the settings in `Base.xcconfig` (no command-line override): `FEEDME_EXTENSIONS = YES` and both extensions embedded; no Debug-only code (each marker it looks for is first found in a Debug build) and none of the screenshots' demo content; ATS has no internet exception; `ITSAppUsesNonExemptEncryption = NO`; every privacy manifest says no tracking and no data collected (fails as expected if tested with `EXTENSIONS=NO`) |
| `node scripts/check-starter-feeds.mjs` | every first-launch topic feed answers, parses, has a recent item and https episodes |
| `python3 scripts/check-site.py` | `site checks: all passed` (tags balanced, links and anchors resolve, the `redirect_uri` link near the top, no email address) |
| `python3 scripts/check-listing.py` | `listing checks: all passed`, with each field's length against its limit (section 4) |
| `ios/scripts/store-shots.sh` | `7 screenshots, 1320x2868 (6.9in)`; then open `ios/build/store-shots/6.9in/contact-sheet.png` and look at every one |
| `curl -s https://paulgibeault.github.io/feed-me/ \| grep redirect_uri` | the `feedme://auth-callback` link, after `site/publish.sh` |
| `curl -s https://paulgibeault.github.io/feed-me/privacy.html \| grep 'Last updated'` | the date of the policy you checked |

### 2. Build and release steps

1. **Paid team and extensions on.** In `ios/Config/Base.xcconfig`: the paid team's `DEVELOPMENT_TEAM` and
   `FEEDME_EXTENSIONS = YES` (Part 1, step 1). Run `ios/scripts/install-device.sh` once so automatic signing registers
   the extensions and the App Group; on the phone, check Add Widget → Feed Me and Safari → Share → Feed Me.
   The widgets, the share extension and Siri are what show App Review that Feed Me is more than a web page
   (guideline 4.2), so **never submit a build without them**. `ios/scripts/check-release.sh` fails unless the
   xcconfig turns them on and both are embedded, and `ios/scripts/testflight.sh` refuses to upload a build with
   `FEEDME_EXTENSIONS` not `YES` (`--export-only` still runs, with a warning).
2. **Version.** `MARKETING_VERSION = 1.0` for the first release. Commit, then run section 1 (`release-gate.sh` first).
3. **Publish the site** (`site/publish.sh`, which runs `check-site.py` first) and check it with the two `curl` lines.
   The privacy policy and support URLs must work before you submit.
4. **Upload**: `ios/scripts/testflight.sh`. It runs `release-gate.sh` again, refuses uncommitted changes, and after
   the upload tags the commit `build-<N>` and pushes the tag. Wait for "Ready to Test".
5. **Rehearse Beta App Review with external TestFlight.** Feed Me Reader → TestFlight → External Testing → **+** → group
   "Review rehearsal". Add the build and fill in Test Information (beta description: the description's first
   paragraph; feedback email; review notes: section 6, with the screen recording). Beta App Review applies most of
   the same guidelines and usually answers within a day: a rejection here costs nothing. Fix what it finds and
   upload again.
6. **Fill in the App Store version page** (sections 3 to 7), choose the build that passed, and **Add for Review**.
7. **Manual release.** Under Version Release choose "Manually release this version", so we pick the day after
   approval. (Phased release only matters for updates: leave it off for 1.0.)
8. After release: raise `MARKETING_VERSION` before the next upload, and keep the TestFlight routine (Part 1, step 6)
   for the family's builds.

### 3. App Store Connect answers

**App Information**

- **Name** and **subtitle**: section 4.
- **Category**: primary **News**; secondary **Entertainment** (podcasts) or none.
- **Content rights** ("Does your app contain, show, or access third-party content?"): **Yes**. Then "Do you have all
  necessary rights?": **Yes**. Feed Me is a feed reader and podcast player: it shows only what a person chooses to
  subscribe to, fetched from the publishers' own public feeds, credited to them and linking back to them; the app
  ships no third-party content of its own. The first-launch topics are suggestions of public feeds that the person
  ticks to subscribe to; we don't copy, host or alter anyone's content.
- **Age rating**: section 5.
- **License agreement**: Apple's standard EULA.

**Pricing and Availability**

- **Price**: Free. **Availability**: all countries and regions **except China mainland**. There, apps that provide
  news (RSS and feed readers and podcast apps included) need a licence from the authorities, which we don't have,
  and App Review rejects them for that storefront.
- **Distribution**: public, or unlisted: submit normally, then request unlisted distribution at
  <https://developer.apple.com/support/unlisted-app-distribution/> (before or after approval). Unlisted apps don't
  appear in search; anyone with the link can install.
- **EU Digital Services Act**: when App Store Connect asks for trader status, declare **not a trader** (a free app, no
  business, no revenue). A trader has to publish an address, phone number and email on the store page. If that ever
  changes, the declaration changes too.
- **Mac & Apple Vision Pro availability**: Apple enables iPhone apps on Apple Silicon Macs and Apple Vision Pro by
  default (PLA 6.3). Uncheck **Make this app available** for macOS and visionOS under *Pricing and Availability* if
  you only want to support iPhone (and iPad compatibility mode).

**App Privacy: "Data Not Collected"**

Apple's definition: data is *collected* when it leaves the device in a way that lets the developer (or a partner of
the developer) access it for longer than it takes to serve the request in real time. Privacy policy URL:
<https://paulgibeault.github.io/feed-me/privacy.html>. Answer **No, we do not collect data from this app**. Item by
item, with what the app really does:

| Apple's data type | Feed Me | Why it isn't collected |
| --- | --- | --- |
| Contact info, health, financial, sensitive info, contacts | Never asked for or read | n/a |
| Location | Not used. Publishers see the phone's IP address, as with any web request | The request goes straight to the site the person subscribed to; nothing reaches us |
| User content (subscriptions, stars, read state) | On the device; optionally in the person's **own** Home Assistant | Their own server, which we can't reach, not a partner of ours |
| Browsing history (what is read) | On the device only; the widgets' summary is in the App Group, also on the device | Never transmitted |
| Search history | In-app list search is local-only; the app never scrapes YouTube search. When you explicitly search by name in Add Feed or Pair, only the term you enter (or the show's title/host when pairing) goes to Apple iTunes Search (podcasts) or Wikidata's public API (`P2397` YouTube channel / `P856` official website) | Real-time public lookups only when the user searches in Add Feed or Pair; never logged or linked to a user |
| Identifiers (user ID, device ID, advertising ID) | None: no accounts with us, no advertising identifier | n/a |
| Usage data, diagnostics | No analytics, crash-reporting or advertising code (every privacy manifest: no tracking, no collected types) | Apple's own opt-in crash reports are Apple's, not an SDK of ours |
| Siri requests | Voice handled by Apple; the app gets the action (and an address or search term, for Add Feed) | Apple's service |
| Apple Podcasts links, search & pairing | The podcast's ID (or user-entered search term / show metadata when adding or pairing) goes to Apple's public iTunes API to find its RSS feed | A real-time request to Apple; nothing kept by us |
| YouTube | Videos play through `yt.html` on GitHub Pages, which embeds youtube-nocookie.com and stores nothing; adding, sharing, or pairing a YouTube link may query YouTube's public oEmbed endpoint and read `<link rel="alternate">` on channel URLs | GitHub's ordinary server logs aren't something the app or we use; YouTube is the publisher being watched |

Tracking: **No** (no data linked with other companies' data, no advertising identifier, no tracking domains).

**Export compliance**: answered in the build (`ITSAppUsesNonExemptEncryption = NO` in `Base.xcconfig`): the app uses
only Apple's HTTPS and Keychain, which are exempt. App Store Connect doesn't ask; no documents or annual report are
needed.

**Accessibility Nutrition Labels** (App Store Connect → the app → Accessibility). Skip VoiceOver and Voice Control
for 1.0 (not claiming them until verified on a real phone).

Apple asks, per feature, whether people can complete the app's **common tasks** with it: here, picking topics on
first launch, adding a feed, reading an article (and the full article), starring, playing a podcast (play, pause,
skip, speed, sleep timer), and changing settings. Claim a feature only if all of those work with it. What was checked
is in `ios/README.md` (Accessibility) and in the Phase C pull request.

| Feature | Answer | Why |
| --- | --- | --- |
| VoiceOver | **No** (not claimed for 1.0) | Automated accessibility audits pass (`ios/scripts/uitest-sim.sh`), but VoiceOver isn't being claimed for 1.0. |
| Voice Control | **No** (not claimed for 1.0) | Not being claimed for 1.0. |
| Larger Text | **Yes** | The whole interface follows the iPhone's text size, up to the largest accessibility size, and the reader's own text size adds to it. Checked in screenshots at the default size, Extra Extra Extra Large and Accessibility XXXL, on iPhone SE and iPhone 16 Pro. |
| Dark Interface | **Yes** | Theme Auto (the default) follows the system's Dark Mode; the launch screen and the web view's background are dark too. Light, Sepia and Dark can also be chosen in Settings. |
| Differentiate Without Color | **Yes** | Nothing is told by colour alone: unread articles have a dot *and* a bolder title, starred ones a filled star, a chosen option a filled background *and* VoiceOver state, feed errors an "!" with the message. |
| Sufficient Contrast | **Yes** | The app's text meets WCAG AA (4.5:1) in Light, Sepia and Dark, icons 3:1; buttons on the accent colour use white (Light, Sepia) or near-black (Dark) text. Publishers' pictures and the text inside articles' own images are theirs. |
| Reduced Motion | **Yes** | With Reduce Motion on, the page turns off its transitions and animations (sheets, the reader sliding in, the player, spinners); the app's own sheets are the system's, which follow the setting. |
| Captions | **No** | Podcasts are audio only and feeds rarely include transcripts; YouTube videos play in YouTube's player, whose captions are YouTube's, not Feed Me's. |
| Audio Descriptions | **No** | Feed Me has no video of its own. |

### 4. Listing copy

`python3 scripts/check-listing.py` checks each block below against its limit and prints the counts. Limits: name 30,
subtitle 30, promotional text 170, keywords 100 bytes, description 4000, What's New 4000 (characters). Keywords
don't repeat words already in the name or subtitle (those count anyway), and name no other apps or companies
(guideline 2.3.7).

<!-- listing: name 30 -->
```text
Feed Me Reader
```

The name under the icon on the phone stays "Feed Me" (`CFBundleDisplayName`).

<!-- listing: subtitle 30 -->
```text
RSS feeds & podcast player
```

<!-- listing: promotional-text 170 -->
```text
Follow the sites, newsletters and podcasts you choose. Read full articles in a clean view, listen offline, and catch up from widgets or Siri. No ads, no tracking.
```

<!-- listing: keywords 100 -->
```text
news,atom,blog,newsletter,offline,audio,episodes,widget,articles,reading,listen,headlines,magazine
```

<!-- listing: description 4000 -->
```text
Feed Me is a calm reader for the things you chose to follow: news sites, blogs, newsletters, video channels and podcasts, all in one place, with no account to create.

START IN SECONDS
• Pick a few topics on first launch, or paste any site, newsletter or podcast link and Feed Me finds its feed.
• In Safari or any other app, Share → Feed Me follows the site you're looking at.
• Bring your subscriptions from another reader with an OPML file.
• Keep feeds in folders, and rename or merge a whole folder in one step.

READ
• New stories arrive as cards, grouped by day.
• Open the full article in a clean reading view, in light, sepia or dark, with the typeface and text size you like.
• Star what you want to keep. What you've read stays out of the way.

LISTEN
• A real podcast player: lock-screen, Control Center and AirPods controls, 15 seconds back and 30 forward, chapters, speed control and a sleep timer.
• Your place in every episode is remembered.
• New episodes download automatically, on Wi-Fi only if you like, and played ones are cleaned up for you.

WIDGETS, SIRI AND SHORTCUTS
• Listening: the episode you're on, with a play and pause button on the Home Screen; on the Lock Screen, the episode and its progress.
• Unread: how many stories are waiting, and the newest headlines.
• Ask Siri to resume your podcast, play the latest episode or show your unread articles, or use Feed Me's actions in the Shortcuts app.

OFFLINE
• Articles whose feed sends only a teaser are saved in full, with their pictures, so there's always something to read on the train.

PRIVATE
• No account, no ads, no analytics, no tracking. Feed Me fetches feeds straight from the people who publish them, and what you read stays on your iPhone.
• If you run Home Assistant at home, you can sign in to it to keep your subscriptions and stars in step across your devices. It's entirely optional.

Feed Me is open source.
```

**What's New**: App Store Connect has no What's New field for an app's first version. Use this as the TestFlight
"What to Test" text for the 1.0 build, and as a starting point for 1.0.1:

<!-- listing: whats-new 4000 -->
```text
The first release of Feed Me: follow sites, newsletters and podcasts, read full articles in a clean view, and listen with a real podcast player. With Home Screen and Lock Screen widgets, Siri and Shortcuts actions, and Add to Feed Me in the share sheet.
```

- **Support URL**: <https://paulgibeault.github.io/feed-me/>. **Marketing URL**: optional (the same page).
- **Copyright**: `2026 Paul Gibeault`.

### 5. Age rating

Answer Apple's questionnaire (the one introduced in 2025, with ratings 4+, 9+, 13+, 16+ and 18+) for what the app
itself does:

- **In-app controls** (parental controls, age assurance): **No**.
- **Capabilities**:
  - **Unrestricted web access: Yes.** Feed Me shows whatever the feeds a person adds contain (any site's articles,
    pictures and embedded videos) and opens their links in a Safari view inside the app. That is unrestricted web
    content in the questionnaire's sense, even though the app isn't a browser.
  - User-generated content, messaging and chat: **No** (nothing is posted or shared between people; Home Assistant
    sync is the person's own data on their own server).
  - Advertising: **No**.
- **Mature themes, medical or wellness topics, sexuality or nudity, violence, chance-based activities**: **None** in
  the app itself. What arrives through feeds the person chooses is what the web access answer covers.
- **Made for Kids**: No.

**Expect the highest rating (18+; 17+ before 2025)** because of the web access answer. That's normal for feed
readers and browsers, and there's no honest way around it short of limiting which feeds can be added. Check the
rating App Store Connect computes before saving; don't change answers to get a lower one.

### 6. Review notes and attachments

App Review Information: **Sign-in required: No** (no demo account). Contact: the owner's name, phone and email (seen
only by Apple). **Notes**:

> Feed Me is a feed and podcast reader. It works fully without any account or sign-in. On first launch a topic
> picker offers public feeds (News, Technology, Science, Podcasts and Videos are ticked): tap Follow, open an article, then
> open an episode from the Podcasts topic to see the native player, lock-screen and AirPods controls, the sleep
> timer and downloads. Any site can be added with Add (for example, paste npr.org).
>
> Native iOS features to try:
> - Widgets: on the Home Screen, Edit → Add Widget → Feed Me. "Listening" (small, medium) shows the episode in the
>   player with a play/pause button that works without opening the app; on the Lock Screen it shows the episode and
>   its progress. "Unread" (small, medium, large, Lock Screen) shows the count and the newest headlines; in the
>   medium and large sizes each headline opens its article. Open the app once first so they have data.
> - Siri and Shortcuts: "Resume my podcast in Feed Me", "Play the latest episode in Feed Me", "Pause my podcast in
>   Feed Me", "Show my unread articles in Feed Me", "Add a feed to Feed Me". The same actions are in the Shortcuts app.
> - Share sheet: in Safari, YouTube, or Apple Podcasts, tap Share → Feed Me. The share extension previews the site's
>   feed directly over HTTPS and lets you pick a folder; the next time Feed Me comes to the front it subscribes.
> - Home Screen Quick Actions & OPML import: long-press the Feed Me icon for Add Feed / Unread / Podcasts, or open
>   any `.opml` file in Feed Me from Files or Mail.
>
> "Home Assistant" in Settings is optional and off by default. Home Assistant is open-source home automation software
> that people run on their own server at home; Feed Me can use the person's own server to sync subscriptions and
> stars between their devices. We can't give reviewers access to a private home server, so the attached screen
> recording shows sign-in and sync. No data is sent to us: the app has no backend of its own, no analytics and no ads.
>
> Articles and episodes are fetched directly from the publishers' public feeds, over HTTPS only. YouTube videos in
> feeds play in YouTube's own embedded player (privacy-enhanced mode) through a small page on our GitHub Pages site;
> the app never scrapes YouTube search or internal page data — only standard `<link rel="alternate">` feed
> autodiscovery on channel pages and YouTube's public oEmbed endpoint for video links. When a person searches by name
> in Add Feed or Pair, only their search term goes to Apple's public iTunes API (podcasts) and Wikidata's public API.

**Attach a screen recording** (under a minute; on the phone via Control Center → Screen Recording, or on a Mac with
`Cmd+Shift+5` showing your mirrored iPhone next to Feed Me in Safari): Settings → Home Assistant → enter the address →
sign in on Home Assistant's page → back in Feed Me, add a feed → on the second device signed in to the same account,
the feed appears. Before recording, make sure nothing personal is on screen: the Home Assistant address and user name
show, so use a test user and an address you don't mind Apple seeing.

### 7. Screenshots

Made by `ios/scripts/store-shots.sh` from **made-up demo content only** (guideline 5.2: no publishers' names, logos or
pictures): invented publications, two invented podcasts, and a made-up video channel with our own text, pictures drawn by
`ios/scripts/store-art.swift`, and episodes spoken by macOS `say` (`ios/scripts/store-demo.py`), served on 127.0.0.1
to a Debug build (`FeedMe/StoreShots.swift`, launch argument `-FeedMeStoreShots`). Their web addresses use the
reserved `.example` domain. None of it is in the app, not even a Debug build: the steps come from the local server,
and `check-release.sh` looks for every demo name in the Release build. The status bar is 9:41 with full signal and
battery. One command regenerates them all (about two minutes), for example after a UI change:

```sh
ios/scripts/store-shots.sh                       # iPhone 16 Pro Max → ios/build/store-shots/6.9in/ (git-ignored)
ios/scripts/store-shots.sh "iPhone 15 Pro Max"   # 1290 × 2796, also accepted in the 6.9" slot
NOBUILD=1 ios/scripts/store-shots.sh             # reuse the last build after changing only the demo content
```

Upload in this order (the version page → iPhone 6.9" Display):

| File | Shows |
| --- | --- |
| `01-cards.png` | The card list, Today, with the publications' icons |
| `02-article.png` | The reading view |
| `03-player.png` | The full podcast player: chapters, sleep timer, speed, skip |
| `04-widgets.png` | Listening (medium and small) and Unread (small and large) on a plain wallpaper: the app's real widget views with the data the widgets get, at Home Screen sizes and margins, each with the app's name under it. iOS can't place widgets on the simulator's Home Screen by script, so this is a composite (no app icons or dock) |
| `05-topics.png` | The first-launch topic picker: the real topics and defaults (News, Technology, Science, Podcasts and Videos ticked), filled with the made-up publications |
| `06-episode-dark.png` | A podcast episode with show notes and chapter links, dark theme, the mini player |
| `07-settings-dark.png` | Settings: themes, typeface, text size, offline downloads, dark |

- **Sizes**: the 6.9" set (1320 × 2868) is the one App Store Connect requires; it scales it down for smaller iPhones.
  A 6.5" set (1284 × 2778) is needed only without a 6.9" one, and this Mac has no simulator of that size. No iPad
  set: the app is iPhone only.
- **Replace the widgets composite with a real Home Screen before submitting** (recommended, by hand, once). After a
  `store-shots.sh` run the demo app is still installed with its data, and the run's last line gives the simulator's
  id, the demo folder, the port and the output folder (`for a real Home Screen: UDID=… DEMO=… PORT=… OUT=…`). Paste
  those four assignments into the shell, then:
  ```sh
  python3 ios/scripts/range_serve.py "$DEMO" "$PORT" &   # the demo feeds, pictures and episodes again
  xcrun simctl launch "$UDID" dev.garage.feedme           # the widgets get fresh data
  ```
  In the simulator: open Feed Me's article list once, go to the Home Screen, touch and hold → Edit → Add Widget →
  Feed Me: Listening (medium) and Unread (large); move other apps' icons to another page. Then:
  ```sh
  xcrun simctl status_bar "$UDID" override --time 9:41 --dataNetwork wifi --wifiMode active --wifiBars 3 \
    --cellularMode active --cellularBars 4 --operatorName '' --batteryState discharging --batteryLevel 100
  xcrun simctl io "$UDID" screenshot "$OUT/04-widgets.png"
  xcrun simctl status_bar "$UDID" clear; kill %1
  ```
  Look at it: only Feed Me's widgets and Apple's own icons. A later `store-shots.sh` run replaces it with the
  composite again (it uninstalls the app and starts the folder afresh).
- **Not captured**: the Lock Screen with the Now Playing controls. A simulator can't be locked by script, and a
  screenshot from a phone would show a real show's artwork unless it plays the demo episode (served from the Mac to a
  Debug build). The player screenshot shows the same controls.
- Plain screenshots, no captions or device frames.


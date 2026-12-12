# Feed Me: TestFlight and App Store runbook

How to get Feed Me onto family phones through TestFlight, and later onto the App Store. Part 1 is needed
now. Part 2 waits until we decide to submit for review (see `ios-app-plan.md`, Distribution).

Nothing here is automatic: each step is done by the owner, in a browser or in Xcode.

## Part 1. TestFlight for the family

### 1. Enroll in the Apple Developer Program

- Go to <https://developer.apple.com/programs/enroll/> and enroll **as an individual** with your own Apple ID
  (two-factor authentication on, your legal name). It costs $99 a year.
- Approval usually takes a day or two. You get an email when the membership is active.
- Check the agreements: App Store Connect → Business (or Agreements, Tax, and Banking). The free-apps
  agreement must be accepted by you, the Account Holder. No bank or tax forms are needed for a free app.
- In Xcode → Settings → Accounts, select your Apple ID and click Download Manual Profiles (or just reopen
  Xcode). A second team appears next to "Paul Gibeault (Personal Team)". The paid team has a **new team ID**
  (10 characters; also shown at developer.apple.com → Account → Membership details).
- Put that team ID in `ios/Config/Base.xcconfig` (`DEVELOPMENT_TEAM`) and commit it. From then on both
  `install-device.sh` and `testflight.sh` sign with the paid team. Development installs now last a year, not 7 days.
- In the same file set **`FEEDME_EXTENSIONS = YES`**. This turns on the Home Screen and Lock Screen widgets and
  "Add to Feed Me" in the share sheet, which share data with the app through an App Group (the free team can't have
  one, so they're off until now). Then run `ios/scripts/install-device.sh` once with Xcode signed in to the paid
  account: automatic signing registers the extensions' App IDs (`dev.garage.feedme.widgets`,
  `dev.garage.feedme.share`) and the App Group `group.dev.garage.feedme`, and adds the group to all three. If it
  says it can't, do step 2 first, then add them by hand: Identifiers → **+** → App Groups →
  `group.dev.garage.feedme`; then each of the three App IDs → App Groups → Configure → tick it. Check on the phone:
  long-press the Home Screen → Edit → Add Widget → Feed Me; and Safari → Share → Feed Me.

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
   - Platform iOS; Name **Feed Me**; Primary language English (U.S.); Bundle ID `dev.garage.feedme`;
     SKU `feedme-ios`; User access Full Access.
   - **The name must be unique on the whole App Store**, and "Feed Me" may be taken. If it is, try in order:
     "Feed Me: Feeds & Podcasts", "Feed Me - RSS & Podcasts", "Feed Me Reader" (30 characters at most). The
     name under the icon on the phone stays "Feed Me" either way (`CFBundleDisplayName`). You can change the
     store name later, before the first public release.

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
- The build appears in App Store Connect → Feed Me → TestFlight as "Processing" for 5 to 30 minutes, then
  "Ready to Test". Apple emails you when it's ready.
- Archives and logs stay in `ios/build/testflight/<build>/` (git-ignored).

### 5. Add the family as testers

Internal testing needs no review and allows up to 100 people. Each tester must be a user of your App Store
Connect team.

1. App Store Connect → Users and Access → **+**. Their name and the email of their Apple ID. Role
   **Marketing**: internal testers need Admin, App Manager, Developer or Marketing, and Marketing can't
   upload or remove builds. Under Apps, give access to Feed Me only.
2. They accept the email invitation (once).
3. Feed Me → TestFlight → Internal Testing → **+** → group "Family". Add the users. Turn on **Automatic
   distribution** so every new build reaches them without another step.
4. On each phone: install **TestFlight** from the App Store, open the invite email on the phone (or open
   TestFlight while signed in with the same Apple ID), then Install. Turn on Automatic Updates in TestFlight.

Someone who can't be an App Store Connect user (for example a child's Apple ID) can join an **external**
group instead: Feed Me → TestFlight → External Testing → **+**, add their email or share a public link. The
first build sent to an external group goes through a short Beta App Review (usually a day), and needs a beta
description and a feedback email under Test Information.

### 6. Keep it working: the 90-day rule

- Every TestFlight build stops opening **90 days after upload**. TestFlight shows the days left.
- Routine: run `ios/scripts/testflight.sh` at least once a month, even with no changes. Set a monthly
  calendar reminder.
- The Developer Program membership renews yearly. If it lapses, TestFlight builds stop working.
- After a version is released on the App Store, raise `MARKETING_VERSION` (1.0 → 1.1) before the next upload.

### Blocked until enrollment

| Step | Blocked by |
| --- | --- |
| Paid team ID in `Base.xcconfig` | Enrollment |
| App ID and App Store Connect record | Enrollment |
| API key | Enrollment (Account Holder) |
| `testflight.sh` upload | All of the above. Today it stops with "free personal team: enroll first" |
| Widgets and "Add to Feed Me" (`FEEDME_EXTENSIONS = YES`: the App Group) | Enrollment |
| iCloud sync | Enrollment |

What works today with the free team: `install-device.sh` (7-day installs), simulator builds (with the widgets and
share extension too: the simulator needs no provisioning), Siri, Shortcuts and `feedme://` links on the phone, and
`testflight.sh --export-only`, which archives fine and then explains that App Store export needs the paid program.

## Publishing the support site

The `site/` folder is the support page, privacy policy and YouTube player page for <https://paulgibeault.github.io/feed-me/>.
It is **needed before the app's Home Assistant sign-in works**: Home Assistant fetches that page as the app's
OAuth `client_id` and reads `<link rel="redirect_uri" href="feedme://auth-callback">` from it. Your Home
Assistant must be able to reach github.io.

The repo is public, and GitHub Pages serves the `gh-pages` branch, whose root is `site/`. To publish a change to
`site/`, commit it and run `site/publish.sh`. It publishes the committed `site/` of the current checkout. Check that
`curl -s https://paulgibeault.github.io/feed-me/ | grep redirect_uri` prints the link.

## Part 2. App Store submission (later)

Only after the app has been in daily use and the plan's "If we go for App Store review later" items are done:
bundled web code, native sign-in, the standalone layer, https-only networking.

### Checklist

- [ ] **Build**: an uploaded build that passed TestFlight; `MARKETING_VERSION` set for the release.
- [ ] **Screenshots**: iPhone 6.9" (1320 × 2868) or 6.5" (1284 × 2778), 3 to 10. iPhone only, so no iPad
      screenshots. Use feeds we can show: our own, public-domain or Creative Commons content, or made-up
      demo items. **No publishers' logos, names or article pictures** (guideline 5.2, intellectual property).
      Suggested set: card list, article reader, Now Playing with lock-screen controls, the Home Screen with the
      Listening and Unread widgets, "Add to Feed Me" in Safari's share sheet, downloads, settings with themes.
- [ ] **Extensions on**: the build has `FEEDME_EXTENSIONS = YES` (Part 1, step 1), so the widgets and the share
      extension are in it. They and Siri are what reviewers see as more than a web page (guideline 4.2).
- [ ] **App Privacy** (App Store Connect → App Privacy): **Data Not Collected**. Privacy policy URL
      <https://paulgibeault.github.io/feed-me/privacy.html>. Before answering, check the app still matches
      the policy. The app talks only to the publishers of the feeds a person follows (feeds, pages, pictures,
      episodes and each site's own icon), to `paulgibeault.github.io` for the YouTube player page, to YouTube's
      privacy-enhanced embed when a video plays, to Apple's iTunes lookup service for a pasted Apple Podcasts
      link, and to the person's own Home Assistant if they connect one. A pasted YouTube channel page is read
      once, only for the feed it offers (`<link rel="alternate">`); the app never reads YouTube's internal page
      data, YouTube search or Substack's unpublished API. It never uses Google's favicon service or rss2json.com
      (the web app still does, as it can't read other sites without a proxy; the policy has a "web version"
      section). `site/privacy.html` says all this; publish it with `site/publish.sh` before submitting.
- [ ] **Release note**: in the app, feeds no longer go through any proxy. A feed that only ever loaded through
      rss2json (a site that blocks the app's direct request) now shows its error instead, in the app only; the
      web app is unchanged.
- [ ] **Starter feeds**: `node scripts/check-starter-feeds.mjs` passes (every first-launch topic feed answers,
      parses, has a recent item and https episodes).
- [ ] **Accessibility Nutrition Labels** (App Store Connect → the app → Accessibility): the draft below. Before
      answering, do the on-device checks it lists (VoiceOver and Voice Control can't run in the simulator).
- [ ] **Age rating**: answer the questionnaire honestly. Feed Me shows whatever web content the feeds a
      person adds contain, and opens links in a Safari view, which the questionnaire may count as
      unrestricted web access and a higher rating. Expect that.
- [ ] **Category**: News. Secondary: none, or Entertainment.
- [ ] **Support URL** <https://paulgibeault.github.io/feed-me/>; **Marketing URL** optional (same page).
- [ ] **Copyright**: "2026 Paul Gibeault".
- [ ] **Price**: Free. **Availability**: choose countries.
- [ ] **Review notes and a screen recording** (below). Reviewers can't reach the house: the app must be useful
      with no Home Assistant and no Mac Studio. No demo account is needed because sign-in is optional.
- [ ] **Unlisted or public**: for unlisted, submit normally, then request unlisted distribution at
      <https://developer.apple.com/support/unlisted-app-distribution/> (before or after approval). Unlisted apps
      don't appear in search; anyone with the link can install. Public is the default.
- [ ] Release: manual release after approval, so we pick the day.

### Accessibility Nutrition Labels (draft)

Apple asks, per feature, whether people can complete the app's **common tasks** with it: here, picking topics on
first launch, adding a feed, reading an article (and the full article), starring, playing a podcast (play, pause,
skip, speed, sleep timer), and changing settings. Claim a feature only if all of those work with it. What was checked
is in `ios/README.md` (Accessibility) and in the Phase C pull request.

| Feature | Answer | Why |
| --- | --- | --- |
| VoiceOver | **Yes**, after the device check | Every control has a name and state (Star pressed, Play/Pause, the position slider's time), each article is one button that starts with its title, groups are headings, dialogs and the player are modal, toasts are spoken. Xcode's accessibility audit passes on every screen (`ios/scripts/uitest-sim.sh`). Swipe actions on cards are also buttons in the reader. **Check on a phone**: VoiceOver can't run in the simulator. |
| Voice Control | **Yes**, after the device check | The same names: icon buttons are "Back", "Star", "Share", "Refresh", "Show feeds"… and buttons with text are named by their text, so "Tap Star" or "Show numbers" work. **Check on a phone.** |
| Larger Text | **Yes** | The whole interface follows the iPhone's text size, up to the largest accessibility size, and the reader's own text size adds to it. Checked in screenshots at the default size, Extra Extra Extra Large and Accessibility XXXL, on iPhone SE and iPhone 16 Pro. |
| Dark Interface | **Yes** | Theme Auto (the default) follows the system's Dark Mode; the launch screen and the web view's background are dark too. Light, Sepia and Dark can also be chosen in Settings. |
| Differentiate Without Color | **Yes** | Nothing is told by colour alone: unread articles have a dot *and* a bolder title, starred ones a filled star, a chosen option a filled background *and* VoiceOver state, feed errors an "!" with the message. |
| Sufficient Contrast | **Yes** | The app's text meets WCAG AA (4.5:1) in Light, Sepia and Dark, icons 3:1; buttons on the accent colour use white (Light, Sepia) or near-black (Dark) text. Publishers' pictures and the text inside articles' own images are theirs. |
| Reduced Motion | **Yes** | With Reduce Motion on, the page turns off its transitions and animations (sheets, the reader sliding in, the player, spinners); the app's own sheets are the system's, which follow the setting. |
| Captions | **No** | Podcasts are audio only and feeds rarely include transcripts; YouTube videos play in YouTube's player, whose captions are YouTube's, not Feed Me's. |
| Audio Descriptions | **No** | Feed Me has no video of its own. |

### Listing copy (draft)

**Name**: Feed Me (fallbacks in step 2)

**Subtitle** (28/30): Feeds, articles and podcasts

**Promotional text** (170/170):
Follow the sites, newsletters and podcasts you choose. Read full articles in a clean view, listen with
lock-screen controls, and take it all offline. No ads, no tracking.

**Keywords** (99/100):
`rss,atom,reader,podcasts,podcast player,news,newsletters,blogs,offline reading,articles,feeds,audio`

**Description**:

> Feed Me is a calm reader for the things you actually chose to follow: news sites, blogs, newsletters,
> video channels and podcasts, all in one place.
>
> READ
> • Paste a site, a newsletter or a podcast link and Feed Me finds its feed.
> • New stories arrive as cards, grouped by day.
> • Open the full article in a clean reading view, in light, sepia or dark, with the type size you like.
> • Star what you want to keep. Everything you've read stays out of the way.
>
> LISTEN
> • A real podcast player: lock-screen and AirPods controls, 15 seconds back and 30 forward, speed control
>   and a sleep timer.
> • Your place in every episode is remembered.
> • Download episodes to listen offline; played ones are cleaned up for you.
>
> OFFLINE
> • New episodes and articles, with their pictures, can be saved automatically, on Wi-Fi only if you like.
>
> PRIVATE
> • No account, no ads, no analytics, no tracking. Feed Me fetches feeds straight from the people who publish
>   them, and your reading stays on your iPhone.
> • If you run Home Assistant at home, you can sign in to it to sync your subscriptions and stars between
>   devices. It's entirely optional.

**Review notes** (App Review Information → Notes):

> Feed Me is a feed and podcast reader. It works fully without signing in: on first launch, pick a few topics
> (News, Technology, Science and Podcasts are ticked) or add a feed of your own (for example paste npr.org into
> Add), open an article, and play a podcast episode to see the native player, lock-screen controls and
> downloads.
>
> "Sign in to Home Assistant" is optional. Home Assistant is open-source home automation software that
> people run on their own server at home; Feed Me can use the person's own server to sync subscriptions
> between their devices. We can't give reviewers access to a private home server, so the attached screen
> recording shows sign-in and sync. No data is sent to us; the app has no backend of its own.
>
> Articles and episodes are fetched directly from the publishers' public feeds. The app uses only standard
> HTTPS (ITSAppUsesNonExemptEncryption = NO).
>
> Native iOS features to try: podcasts play through the system player (lock screen, AirPods, Control Center,
> sleep timer, background downloads). Home Screen and Lock Screen widgets: "Listening" with a play/pause button
> and "Unread" with the newest headlines. In Safari, Share → Feed Me adds the site's feed. Siri and the Shortcuts
> app: "Resume my podcast in Feed Me", "Play the latest episode in Feed Me", "Open Starred in Feed Me", "Add a feed
> to Feed Me".

Attach a short screen recording (under a minute): sign in to Home Assistant, add a feed, see it appear on a
second device.

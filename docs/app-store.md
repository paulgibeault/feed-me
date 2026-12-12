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

### 2. Register the bundle ID and create the app record

1. developer.apple.com → Certificates, Identifiers & Profiles → Identifiers → **+** → App IDs → App.
   Description "Feed Me", Bundle ID **Explicit** `dev.garage.feedme`. No extra capabilities are needed today
   (background audio is an Info.plist setting, not a capability). Later: App Groups, Siri, iCloud as the
   plan's milestones add them.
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
| iCloud sync, App Groups, Siri capabilities | Enrollment |

What works today with the free team: `install-device.sh` (7-day installs), simulator builds, and
`testflight.sh --export-only`, which archives fine and then explains that App Store export needs the paid program.

## Publishing the support site

The `site/` folder is the support page and privacy policy for <https://paulgibeault.github.io/feed-me/>.
It is **needed before the app's Home Assistant sign-in works**: Home Assistant fetches that page as the app's
OAuth `client_id` and reads `<link rel="redirect_uri" href="feedme://auth-callback">` from it. Your Home
Assistant must be able to reach github.io.

GitHub Pages can publish only the repo root or `/docs` from a branch, and the repo root is the web app, so
publish `site/` with a workflow. When you're ready, add `.github/workflows/pages.yml`:

```yaml
name: Pages
on:
  push: { branches: [main], paths: [site/**] }
  workflow_dispatch:
permissions: { contents: read, pages: write, id-token: write }
jobs:
  deploy:
    runs-on: ubuntu-latest
    environment: { name: github-pages, url: "${{ steps.d.outputs.page_url }}" }
    steps:
      - uses: actions/checkout@v4
      - uses: actions/upload-pages-artifact@v3
        with: { path: site }
      - id: d
        uses: actions/deploy-pages@v4
```

Then repo Settings → Pages → Source: GitHub Actions. Check that
`curl -s https://paulgibeault.github.io/feed-me/ | grep redirect_uri` prints the link.

## Part 2. App Store submission (later)

Only after the app has been in daily use and the plan's "If we go for App Store review later" items are done:
bundled web code, native sign-in, the standalone layer, https-only networking.

### Checklist

- [ ] **Build**: an uploaded build that passed TestFlight; `MARKETING_VERSION` set for the release.
- [ ] **Screenshots**: iPhone 6.9" (1320 × 2868) or 6.5" (1284 × 2778), 3 to 10. iPhone only, so no iPad
      screenshots. Use feeds we can show: our own, public-domain or Creative Commons content, or made-up
      demo items. **No publishers' logos, names or article pictures** (guideline 5.2, intellectual property).
      Suggested set: card list, article reader, Now Playing with lock-screen controls, downloads, settings
      with themes.
- [ ] **App Privacy** (App Store Connect → App Privacy): **Data Not Collected**. Privacy policy URL
      <https://paulgibeault.github.io/feed-me/privacy.html>. Before answering, check the app still matches
      the policy: today the web code loads feed icons from Google's favicon service and keeps rss2json.com as
      a last-resort feed proxy. Both receive only a domain or feed address, but a reviewer may ask; replacing
      them (icons from the publisher's site, no public proxy in the app) makes the answer simpler.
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

> Feed Me is a feed and podcast reader. It works fully without signing in: on first launch, add a feed
> (for example paste npr.org into Add) or use the starter feeds, open an article, and
> play a podcast episode to see the native player, lock-screen controls and downloads.
>
> "Sign in to Home Assistant" is optional. Home Assistant is open-source home automation software that
> people run on their own server at home; Feed Me can use the person's own server to sync subscriptions
> between their devices. We can't give reviewers access to a private home server, so the attached screen
> recording shows sign-in and sync. No data is sent to us; the app has no backend of its own.
>
> Articles and episodes are fetched directly from the publishers' public feeds. The app uses only standard
> HTTPS (ITSAppUsesNonExemptEncryption = NO).

Attach a short screen recording (under a minute): sign in to Home Assistant, add a feed, see it appear on a
second device.

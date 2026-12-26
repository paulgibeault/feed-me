#if DEBUG
import SwiftUI
import WebKit

/// Development-only check of the native features (FeedMe/Shortcuts.swift), run by scripts/selftest-sim.sh with
/// `-FeedMeNativeTest <phase>` and `-FeedMeNativeFeed <podcast feed URL>`:
/// - `picker` (a new install): Add Feed while the first-launch topics are on screen, then Follow: the topics still ticked
///   are added alongside the feed, not lost.
/// - `intents`: Add Feed (the page finds and subscribes to the feed), the page's snapshot and the widget entries made
///   from it, Open List, feedme:// links opened through iOS, Play
///   Latest / Pause / Resume, a link shared with "Add to Feed Me"; draws the widgets into Documents/widgets/.
/// - `cold`: Play Latest Episode as the app starts, before the page: the page, reopening its own older episode, must
///   end up showing the one playing.
/// - `cold-resume`: Resume Podcast as the app starts, with nothing in the player: the last episode, from its place.
///   Then that episode plays to the end, and Resume must play the newest unplayed one rather than start it over.
/// - `cold-unknown`: an episode whose article the page doesn't have, started as the app starts: the page shows it
///   from the episode data the app sends.
/// - `hardening` (#43): answers over the size limits are refused (with and without a Content-Length), not held in
///   memory; a very tall picture is kept at most 4000 px long; NaN, ∞ and huge numbers through the bridge don't crash;
///   saved places evict the oldest and still read the older format; switching episodes saves the place left.
/// Logs `SELFTEST native-<step> <json>` lines.
@MainActor
enum NativeSelfTest {
    static var phase: String? { UserDefaults.standard.string(forKey: "FeedMeNativeTest") }
    private static var started = false

    /// From FeedMeApp.init: an intent arriving as the app starts, as Siri or the widget would.
    static func atLaunch() {
        switch phase {
        case "cold": NSLog("SELFTEST native-launch played latest=%@", Podcasts.playLatest() ? "true" : "false")
        case "cold-resume": NSLog("SELFTEST native-launch resumed=%@", Podcasts.resume() ? "true" : "false")
        case "cold-unknown":
            let base = (UserDefaults.standard.string(forKey: "FeedMeNativeFeed") ?? "").replacingOccurrences(of: "feed.xml", with: "")
            let e = EpisodeInfo(id: "st-gone", title: "Episode with no article", show: "Gone show", url: base + "episode.m4a", position: 3, duration: 90)
            AudioEngine.shared.start(e, rate: 1)
            Podcasts.showInPage(e)
            NSLog("SELFTEST native-launch started unknown")
        default: break
        }
    }

    static func pageLoaded(_ web: WKWebView) {
        guard let phase, !started else { return }
        started = true
        Task {
            await waitReady(web)
            switch phase {
            case "picker": await picker(web)
            case "intents": await intents(web)
            case "cold", "cold-resume", "cold-unknown": await cold(web)
            case "hardening":
                await hardening(web)
                await queueTests(web)
            default: break
            }
            NSLog("SELFTEST native-done")
        }
    }

    // MARK: phases

    private static func picker(_ web: WKWebView) async {
        let feed = UserDefaults.standard.string(forKey: "FeedMeNativeFeed") ?? ""
        let before = await js(web, """
            for (let i = 0; i < 40 && !$('#dlg-welcome').open; i++) await new Promise(r => setTimeout(r, 250));
            return { open: $('#dlg-welcome').open, ticked: $$('#w-list input[data-u]:checked').map(i => i.dataset.u), feeds: S.feeds.length };
            """) as? [String: Any] ?? [:]
        _ = try? await AddFeedIntent(address: feed).perform()
        let after = await js(web, """
            for (let i = 0; i < 80 && !S.feeds.some(f => f.url === feed); i++) await new Promise(r => setTimeout(r, 250));
            await new Promise(r => setTimeout(r, 500));
            const mid = { open: $('#dlg-welcome').open, button: $('#w-go').textContent, feeds: S.feeds.map(f => f.url) };
            $('#w-go').click(); // Follow
            await new Promise(r => setTimeout(r, 500));
            return { mid, open: $('#dlg-welcome').open, feeds: S.feeds.map(f => f.url) };
            """, ["feed": feed])
        log("picker", ["before": before, "after": after ?? NSNull(), "feed": feed])
    }

    private static func intents(_ web: WKWebView) async {
        let feed = UserDefaults.standard.string(forKey: "FeedMeNativeFeed") ?? ""
        let feed2 = feed.replacingOccurrences(of: "feed.xml", with: "feed2.xml")
        // start from no subscriptions, so the newest episode is the test's own
        _ = await js(web, """
            while (S.refreshing) await new Promise(r => setTimeout(r, 300));
            S.feeds.splice(0); S.articles.clear(); buildFeedMap(); saveFeeds(); render(); return 'ok';
            """)

        // Add Feed, as Siri or Shortcuts runs it: the app opens and the page finds the feed and subscribes
        _ = try? await AddFeedIntent(address: feed).perform()
        let added = await js(web, """
            for (let i = 0; i < 80 && !S.feeds.some(f => f.url === feed); i++) await new Promise(r => setTimeout(r, 250));
            await new Promise(r => setTimeout(r, 2500)); // the snapshot goes out a second after the lists change
            const f = S.feeds.find(f => f.url === feed);
            const eps = [...S.articles.values()].filter(a => a.feedId === f?.id && a.audio).sort((a, b) => b.date - a.date);
            return { subscribed: !!f, title: f?.title, episodes: eps.map(a => a.title), newest: eps[0]?.id, older: eps[1]?.id,
              dialogOpen: $('#dlg-add').open, view: S.view, unread: counts().total, starred: counts().starred };
            """, ["feed": feed])
        log("add", added)
        let ids = added as? [String: Any] ?? [:]
        let newest = ids["newest"] as? String ?? "", older = ids["older"] as? String ?? ""

        // what the page shared, and the widget entries made from it (the player is empty: the newest episode)
        let page = SharedStore.read(PageSnapshot.self, SharedStore.pageKey)
        let unread = UnreadEntry.current(), listening = ListeningEntry.current()
        log("snapshot", ["group": SharedStore.group != nil, "unread": page?.unread ?? -1, "headlines": page?.headlines.map(\.title) ?? [],
                         "latest": page?.latest?.id ?? "", "latestTitle": page?.latest?.title ?? "",
                         "shows": page?.shows.map { ["id": $0.id, "title": $0.title, "kind": $0.kind, "unread": $0.unread, "art": $0.art ?? "", "priority": $0.priority] } ?? [],
                         "listeningGrid": listening.showsGrid,
                         "unreadEntry": unread.unread, "unreadHeadlines": unread.headlines.count, "listeningEpisode": listening.episode?.id ?? "",
                         "listeningIsLatest": listening.isLatest])
        render("unread-medium", UnreadView(entry: unread, family: .systemMedium), CGSize(width: 338, height: 158))
        render("unread-small", UnreadView(entry: unread, family: .systemSmall), CGSize(width: 158, height: 158))
        render("listening-latest-small", ListeningView(entry: listening, family: .systemSmall), CGSize(width: 158, height: 158))

        // Open List, and feedme:// links (through iOS, as from a widget)
        _ = try? await OpenListIntent(list: .starred).perform()
        log("open-starred", await js(web, "await new Promise(r => setTimeout(r, 800)); return { view: S.view.type };"))
        log("link-unread", await openLink(web, "feedme://open/unread", until: "S.view.type === 'all' && S.settings.filter === 'unread'"))
        log("link-all", await openLink(web, "feedme://open/all", until: "S.view.type === 'all' && S.settings.filter === 'all'"))
        // feedme://feed/<id> (the Listening widget's shows) opens that feed as the drawer does
        let feedId = page?.shows.first?.id ?? ""
        let viaLink = FeedMeLink.feed(feedId).absoluteString
        log("link-feed", (await openLink(web, viaLink, until: "S.view.type === 'feed' && S.view.id === \(json(feedId))") as? [String: Any] ?? [:])
            .merging(["id": feedId, "link": viaLink, "viewId": await js(web, "return S.view.id || '';") ?? ""]) { a, _ in a })
        log("link-article", await openLink(web, "feedme://article/" + (newest.addingPercentEncoding(withAllowedCharacters: .alphanumerics) ?? ""),
                                           until: "S.selectedId === \(json(newest))"))
        log("link-add", await openLink(web, "feedme://add?url=" + ("https://example.com/blog".addingPercentEncoding(withAllowedCharacters: .alphanumerics) ?? ""),
                                       until: "$('#dlg-add').open && $('#add-url').value === 'https://example.com/blog' && !$('#add-go').disabled"))
        _ = await js(web, "$('#dlg-add').close(); return 1;") // from a link it only fills in the dialog

        // the podcast intents: no page needed, but the page shows what plays
        _ = try? await PlayLatestEpisodeIntent().perform()
        try? await Task.sleep(for: .seconds(4))
        log("play-latest", await playerState(web))
        _ = try? await PausePodcastIntent().perform()
        try? await Task.sleep(for: .seconds(2))
        log("pause", await playerState(web))
        _ = try? await ResumePodcastIntent().perform()
        try? await Task.sleep(for: .seconds(3))
        log("resume", await playerState(web))
        _ = try? await PausePodcastIntent().perform()
        try? await Task.sleep(for: .seconds(2))
        let player = SharedStore.read(PlayerSnapshot.self, SharedStore.playerKey)
        let entry = ListeningEntry.current()
        log("player-snapshot", ["id": player?.episode.id ?? "", "title": player?.episode.title ?? "", "playing": player?.playing ?? true,
                                "position": player?.episode.position ?? 0, "duration": player?.episode.duration ?? 0,
                                "entryEpisode": entry.episode?.id ?? "", "entryIsLatest": entry.isLatest, "entryPlaying": entry.playing,
                                "updatedAgo": player?.updated.map { Date().timeIntervalSince($0) } ?? -1, "entryGrid": entry.showsGrid,
                                "timeline": ListeningEntry.currentTimeline().map { ["in": $0.date.timeIntervalSinceNow, "grid": $0.showsGrid] }])
        shows(player)
        render("listening-paused-small", ListeningView(entry: entry, family: .systemSmall), CGSize(width: 158, height: 158))
        render("listening-paused-medium", ListeningView(entry: entry, family: .systemMedium), CGSize(width: 338, height: 158))
        render("listening-lock", ListeningView(entry: entry, family: .accessoryRectangular), CGSize(width: 172, height: 76), padding: 0)
        render("unread-lock", UnreadView(entry: unread, family: .accessoryRectangular), CGSize(width: 172, height: 76), padding: 0)
        render("unread-large-sample", UnreadView(entry: .sample, family: .systemLarge), CGSize(width: 338, height: 354))

        // a link shared with "Add to Feed Me" while the app is open (from its own share sheet): the extension's
        // notification has the app add it at once
        // (twice before the app takes it: added once, or the second would stop in Add with "already subscribed")
        let shared = SharedStore.share(URL(string: feed2)!) && SharedStore.share(URL(string: feed2)!)
        log("share", await js(web, """
            for (let i = 0; i < 80 && !S.feeds.some(f => f.url === feed2); i++) await new Promise(r => setTimeout(r, 250));
            await new Promise(r => setTimeout(r, 1000));
            return { shared, subscribed: S.feeds.some(f => f.url === feed2), dialogOpen: $('#dlg-add').open, feeds: S.feeds.length };
            """, ["feed2": feed2, "shared": shared]))

        // for the next launch: the page's own episode is the older one, so Play Latest at launch must win over it
        log("prepare-cold", await js(web, """
            playEpisode(older, { autoplay: false }); await new Promise(r => setTimeout(r, 1500)); flush(); saveSettings();
            await new Promise(r => setTimeout(r, 1500));
            return { playing: S.settings.playing, older, newest };
            """, ["older": older, "newest": newest]))
    }

    /// The Listening widget's shows: entries before and after two hours, without shows, an old stored snapshot, the
    /// pictures the app makes; draws them (light and dark) into Documents/widgets/.
    private static func shows(_ live: PlayerSnapshot?) {
        let now = Date()
        let ep = EpisodeInfo(id: "st-ep", title: "Why Bread Rises: A Short History of Yeast", show: "The Kitchen Hour", url: "https://example.com/e.m4a",
                             position: 1260, duration: 2940)
        let art = Dictionary(uniqueKeysWithValues: ListeningEntry.sampleShows.enumerated().map { ($1.id, sampleArt($0)) })
        let showArt: (ShowInfo) -> Data? = { $0.unread == 12 ? nil : art[$0.id] } // one without: its initial
        let page = PageSnapshot(unread: 27, latest: EpisodeInfo(id: "st-new", title: "Ten Loaves", show: "The Kitchen Hour", url: "https://example.com/n.m4a"),
                                shows: ListeningEntry.sampleShows)
        func player(_ ago: TimeInterval?, playing: Bool = false, finished: Bool = false) -> PlayerSnapshot {
            PlayerSnapshot(episode: ep, playing: playing, finished: finished, updated: ago.map { now.addingTimeInterval(-$0) })
        }
        let epArt = sampleArt(1)
        let paused1h = ListeningEntry.timeline(now: now, page: page, player: player(3600), artwork: epArt, showArt: showArt)
        let paused3h = ListeningEntry.make(page: page, player: player(3 * 3600), artwork: epArt, date: now, showArt: showArt)
        let playing = ListeningEntry.timeline(now: now, page: page, player: player(10, playing: true), artwork: epArt, showArt: showArt)
        let stalePlaying = ListeningEntry.make(page: page, player: player(3 * 3600, playing: true), artwork: epArt, date: now, showArt: showArt)
        let never = ListeningEntry.make(page: page, player: nil, artwork: nil, date: now, showArt: showArt)
        let finished = ListeningEntry.make(page: page, player: player(600, finished: true), artwork: nil, date: now, showArt: showArt)
        var bare = page; bare.shows = []
        let noShows = ListeningEntry.make(page: bare, player: player(3 * 3600), artwork: epArt, date: now)
        let oldPlayer = player(nil)
        let noStamp = ListeningEntry.make(page: page, player: oldPlayer, artwork: epArt, date: now, showArt: showArt)
        // a snapshot stored by the previous version: no `shows`, and a player with no `updated`
        let oldPage = try? SharedStore.decoder.decode(PageSnapshot.self, from: Data("""
            {"unread":4,"starred":1,"headlines":[],"latest":{"id":"a","title":"T","show":"S","url":"https://example.com/a.m4a","position":0,"duration":0},"rate":1}
            """.utf8))
        let oldPlay = try? SharedStore.decoder.decode(PlayerSnapshot.self, from: Data("""
            {"episode":{"id":"a","title":"T","show":"S","url":"https://example.com/a.m4a","position":3,"duration":9},"playing":false,"finished":false,"rate":1}
            """.utf8))
        // the picture the app keeps: square, 180 px, from a 16:9 one too
        let wide = UIGraphicsImageRenderer(size: CGSize(width: 480, height: 270)).image { c in UIColor.systemTeal.setFill(); c.fill(CGRect(x: 0, y: 0, width: 480, height: 270)) }
        let square = ShowArt.square(wide.pngData()!).flatMap(UIImage.init(data:))
        var moreUnread = page; moreUnread.shows[0].unread += 1
        var newHeadline = page; newHeadline.headlines = [Headline(id: "h", title: "H", source: "S", date: now)]
        func entry(_ e: ListeningEntry) -> [String: Any] {
            ["grid": e.showsGrid, "episode": e.episode?.id ?? "", "isLatest": e.isLatest, "playing": e.playing,
             "tiles": e.shows.map(\.id), "art": e.shows.filter { $0.artwork != nil }.count, "episodeArt": e.artwork != nil]
        }
        var out: [String: Any] = [:]
        var before = entry(paused1h[0])
        before["entries"] = paused1h.count
        before["switchIn"] = paused1h.count > 1 ? paused1h[1].date.timeIntervalSince(now) : -1
        before["switchGrid"] = paused1h.last?.showsGrid ?? false
        before["switchEpisode"] = paused1h.last?.episode?.id ?? ""
        out["before2h"] = before
        out["after2h"] = entry(paused3h)
        var pl = entry(playing[0]); pl["entries"] = playing.count
        out["playing"] = pl
        out["stalePlaying"] = entry(stalePlaying)
        out["never"] = entry(never)
        out["finished"] = entry(finished)
        out["noShows"] = entry(noShows)
        out["noStamp"] = entry(noStamp)
        out["oldPage"] = ["decoded": oldPage != nil, "shows": oldPage?.shows.count ?? -1, "unread": oldPage?.unread ?? -1] as [String: Any]
        out["oldPlayer"] = ["decoded": oldPlay != nil, "updated": oldPlay?.updated != nil]
        // the App Group contract (#50): missing and mistyped fields take their defaults, a headline or show without an
        // id is left out (not the whole snapshot), and what's written carries the format's version
        let lenient = try? SharedStore.decoder.decode(PageSnapshot.self, from: Data("""
            {"unread":"x","headlines":[{"id":"h1","title":"T","date":1700000000000},{"title":"no id"},{"id":"h2","date":"soon"}],
             "latest":{"id":"a","title":"T"},"next":{"title":"no id"},"shows":[{"id":"s"},{"kind":"video"}]}
            """.utf8))
        let meta = try? SharedStore.decoder.decode(ShareMeta.self, from: Data(#"{"folders":["A",3,"B"]}"#.utf8))
        let written = (try? SharedStore.encoder.encode(EpisodeInfo(id: "a", title: "", show: "", url: ""))).flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: Any] }
        out["lenient"] = ["decoded": lenient != nil, "unread": lenient?.unread ?? -1, "headlines": lenient?.headlines.map(\.id) ?? [],
                          "latest": lenient?.latest?.id ?? "", "latestV": lenient?.latest?.v ?? 0, "next": lenient?.next == nil,
                          "shows": lenient?.shows.count ?? -1, "folders": meta?.folders ?? [], "feedUrls": meta?.feedUrls.count ?? -1,
                          "writtenV": written?["v"] as? Int ?? 0, "h1Date": lenient?.headlines.first?.date.timeIntervalSince1970 ?? 0] as [String: Any]
        out["reload"] = ["showsOnlyUnread": moreUnread.unreadDiffers(page), "showsOnlyListening": moreUnread.listeningDiffers(page),
                         "headlineUnread": newHeadline.unreadDiffers(page), "headlineListening": newHeadline.listeningDiffers(page),
                         "stampOnly": player(5).sameShown(player(50))]
        let w: CGFloat = square.map { $0.size.width * $0.scale } ?? 0, h: CGFloat = square.map { $0.size.height * $0.scale } ?? 0
        out["art"] = ["w": w, "h": h]
        out["link"] = FeedMeLink.feed("a/b c").absoluteString
        out["liveUpdated"] = live?.updated != nil
        log("shows", out)
        let small = CGSize(width: 158, height: 158), medium = CGSize(width: 338, height: 158)
        for dark in [false, true] {
            let s = dark ? "-dark" : "-light"
            render("F-before2h-small" + s, ListeningView(entry: paused1h[0], family: .systemSmall), small, dark: dark)
            render("F-before2h-medium" + s, ListeningView(entry: paused1h[0], family: .systemMedium), medium, dark: dark)
            render("F-after2h-small" + s, ListeningView(entry: paused3h, family: .systemSmall), small, dark: dark)
            render("F-after2h-medium" + s, ListeningView(entry: paused3h, family: .systemMedium), medium, dark: dark)
        }
        render("F-after2h-medium-noart", ListeningView(entry: ListeningEntry.make(page: page, player: player(3 * 3600), artwork: nil, date: now), family: .systemMedium), medium)
        render("F-never-small", ListeningView(entry: never, family: .systemSmall), small)
        render("F-after2h-lock", ListeningView(entry: paused3h, family: .accessoryRectangular), CGSize(width: 172, height: 76), padding: 0)
        render("F-gallery-medium", ListeningView(entry: .sampleShowsEntry, family: .systemMedium), medium)
    }

    /// Made-up artwork for the drawings: a colour and a symbol.
    private static func sampleArt(_ i: Int) -> Data {
        let colors: [UIColor] = [.systemOrange, .systemGreen, .systemIndigo, .systemBrown, .systemMint, .systemPink, .systemTeal, .systemPurple]
        let symbols = ["fork.knife", "figure.hiking", "moon.stars.fill", "hammer.fill", "leaf.fill", "guitars.fill", "map.fill", "tram.fill"]
        let size = CGSize(width: 180, height: 180)
        return UIGraphicsImageRenderer(size: size).image { c in
            colors[i % colors.count].setFill(); c.fill(CGRect(origin: .zero, size: size))
            let cfg = UIImage.SymbolConfiguration(pointSize: 72, weight: .semibold)
            if let s = UIImage(systemName: symbols[i % symbols.count], withConfiguration: cfg)?.withTintColor(.white, renderingMode: .alwaysOriginal) {
                s.draw(in: CGRect(x: (180 - s.size.width) / 2, y: (180 - s.size.height) / 2, width: s.size.width, height: s.size.height))
            }
        }.jpegData(compressionQuality: 0.85)!
    }

    private static func cold(_ web: WKWebView) async {
        try? await Task.sleep(for: .seconds(5))
        log(phase ?? "cold", await playerState(web))
        if phase == "cold-resume" {
            // played to the end while the page is frozen in the background: its snapshot still names this one as the
            // newest, so Resume must play the one after it (`next`). Disable auto-advance for this check so we test
            // Resume-after-stopped-end rather than seamless queue autoplay (covered separately in native-queue).
            _ = await js(web, "clearTimeout(snapTimer); widgetSnapshot = () => {}; S.settings.autoplayNext = false; return 1;")
            AudioEngine.shared.setQueue([], autoplay: false, sleepAtEnd: false)
            AudioEngine.shared.seek(to: (AudioEngine.shared.state()["d"] as? Double ?? 90) - 2)
            try? await Task.sleep(for: .seconds(6))
            let ended = await playerState(web)
            _ = try? await ResumePodcastIntent().perform()
            try? await Task.sleep(for: .seconds(4))
            log("resume-after-end", ["ended": ended ?? NSNull(), "after": await playerState(web) ?? NSNull(),
                                     "latest": SharedStore.read(PageSnapshot.self, SharedStore.pageKey)?.latest?.id ?? ""])
        }
        _ = try? await PausePodcastIntent().perform()
        try? await Task.sleep(for: .seconds(1))
    }

    private static func hardening(_ web: WKWebView) async {
        let base = (UserDefaults.standard.string(forKey: "FeedMeNativeFeed") ?? "").replacingOccurrences(of: "feed.xml", with: "")
        func err(_ f: () async throws -> Any?) async -> String {
            do { _ = try await f(); return "ok" } catch { return error.localizedDescription }
        }
        var out: [String: Any] = [:]
        // over the limits: big.mp4 (40 MB) and big.jpg (20 MB, image/jpeg), with a Content-Length and, under /nolen/, without
        out["fetchBig"] = await err { try await NativeFetch.fetch(URL(string: base + "big.mp4")!, timeout: 20) }
        out["fetchBigStream"] = await err { try await NativeFetch.fetch(URL(string: base + "nolen/big.mp4")!, timeout: 20) }
        out["pictureBig"] = await err { try await ImageStore.shared.save(URL(string: base + "big.jpg")!) }
        out["pictureBigStream"] = await err { try await ImageStore.shared.save(URL(string: base + "nolen/big.jpg")!) }
        out["iconBig"] = await err { try await ImageStore.shared.saveIcon(URL(string: base + "nolen/big.jpg")!) }
        out["showArtBig"] = await ShowArt.picture(base + "nolen/big.jpg") == nil ? "refused" : "kept"
        // under the limits, still read in full (streamed without a Content-Length too)
        let small = try? await NativeFetch.fetch(URL(string: base + "nolen/feed.xml")!, timeout: 20)
        out["fetchSmallStream"] = (small?["text"] as? String)?.contains("Self-test podcast") == true
        out["pictureSmall"] = await err { try await ImageStore.shared.save(URL(string: base + "art.png")!) }
        // a very tall picture (500×12000) is kept at most maxPictureEdge long; Now Playing artwork at ~600 px
        let fmt = UIGraphicsImageRendererFormat(); fmt.scale = 1
        let tall = UIGraphicsImageRenderer(size: CGSize(width: 500, height: 12000), format: fmt).pngData { ctx in
            UIColor.systemTeal.setFill(); ctx.fill(CGRect(x: 0, y: 0, width: 500, height: 12000))
        }
        let kept = (try? ImageStore.shrink(tall)).flatMap(UIImage.init(data:))
        out["tall"] = ["w": kept?.size.width ?? 0, "h": kept?.size.height ?? 0]
        let wide = UIGraphicsImageRenderer(size: CGSize(width: 1500, height: 1000), format: fmt).pngData { ctx in
            UIColor.systemPink.setFill(); ctx.fill(CGRect(x: 0, y: 0, width: 1500, height: 1000))
        }
        let art = AudioEngine.artworkImage(wide, maxPixels: 600)
        out["artwork"] = ["w": art?.size.width ?? 0, "h": art?.size.height ?? 0]

        // saved places: the older format (key → seconds) still reads; trimming keeps the newest
        let d = UserDefaults.standard, key = "feedme.audio.saved"
        d.set(["st-old": 12.5], forKey: key)
        out["oldFormat"] = AudioEngine.saved()["st-old"] ?? -1
        var many: [String: [Double]] = ["st-old": [12.5, 0]]
        for i in 1...54 { many["k\(i)"] = [Double(i), 1_700_000_000 + Double(i)] }
        let trimmed = AudioEngine.trimmed(many)
        out["trim"] = ["count": trimmed.count, "newest": trimmed["k54"] != nil, "dropped": trimmed["k14"] != nil,
                       "lastKept": trimmed["k15"] != nil, "oldFormat": trimmed["st-old"] != nil]

        // switching episodes saves the place left: A starts at 30 s (no save of its own), then B replaces it
        let a = AudioEngine.shared
        a.unload() // the episode the page reopened (an earlier phase's) would be "kept" rather than replaced
        d.removeObject(forKey: key)
        _ = a.load(url: URL(string: base + "episode.m4a")!, key: "st-a", gen: -1, at: 30, rate: 1, restore: false)
        // until it's ready and has sought to 30 s (before it's ready, "t" is the start position)
        for _ in 0..<40 where a.state()["d"] == nil { try? await Task.sleep(for: .milliseconds(250)) }
        try? await Task.sleep(for: .seconds(1))
        for _ in 0..<20 where ((a.state()["t"] as? Double) ?? 0) < 29 { try? await Task.sleep(for: .milliseconds(250)) }
        d.removeObject(forKey: key)
        _ = a.load(url: URL(string: base + "episode2.m4a")!, key: "st-b", gen: -1, at: 0, rate: 1, restore: false)
        out["switchSaved"] = AudioEngine.saved()["st-a"] ?? -1

        // numbers the page should never send, through the bridge: each of these trapped in Int(_:) before
        let bridge = await js(web, """
            const r = [];
            const call = async (m, a) => { try { await native.call(m, a); r.push('ok'); } catch (e) { r.push(String(e)); } };
            await call('audio.load', { url: base + 'episode.m4a', dl: 'st-nan', gen: NaN, at: Infinity, rate: Infinity });
            await call('audio.load', { url: base + 'episode2.m4a', dl: 'st-huge', gen: 1e300, at: 1e300, rate: -1 });
            await new Promise(res => setTimeout(res, 3000)); // ready: the start position is logged as Int(startAt)
            await call('audio.seek', { t: NaN }); await call('audio.seek', { t: -Infinity }); await call('audio.seek', { t: 1e300 });
            await call('doctor.sync', { ytTime: 1e300, ytDur: Infinity, syncOffset: NaN, rate: NaN });
            await call('audio.unload', {});
            return r;
            """, ["base": base])
        out["bridge"] = bridge ?? NSNull()
        d.removeObject(forKey: key)
        log("hardening", out)
    }

    private static func queueTests(_ web: WKWebView) async {
        let base = (UserDefaults.standard.string(forKey: "FeedMeNativeFeed") ?? "").replacingOccurrences(of: "feed.xml", with: "")
        let u1 = URL(string: base + "episode.m4a")!, u2 = URL(string: base + "episode2.m4a")!
        let a = AudioEngine.shared
        let origOnEvent = a.onEvent
        defer {
            a.onEvent = origOnEvent
            PocketHandoff.shared.reset()
            a.selfTestResetQueue()
            a.unload()
            UserDefaults.standard.removeObject(forKey: "feedme.audio.saved")
        }

        var bad: [String] = []
        func check(_ ok: Bool, _ msg: String) { if !ok { bad.append(msg) } }

        a.unload()
        a.selfTestResetQueue()
        PocketHandoff.shared.reset()
        UserDefaults.standard.removeObject(forKey: "feedme.audio.saved")

        let q1 = AudioEngine.QueuedItem(id: "q1", url: u1, title: "Q1", show: "S", art: nil, at: 0, rate: 1, video: false, ytArticleId: nil, ytVideoId: nil, syncOffset: 0)
        let q2 = AudioEngine.QueuedItem(id: "q2", url: u2, title: "Q2", show: "S", art: nil, at: 5, rate: 1, video: false, ytArticleId: "art-2", ytVideoId: "vid12345678", syncOffset: 3)
        let q3 = AudioEngine.QueuedItem(id: "q3", url: u1, title: "Q3", show: "S", art: nil, at: 0, rate: 1, video: false, ytArticleId: nil, ytVideoId: nil, syncOffset: 0)

        var events: [(String, [String: Any])] = []
        a.onEvent = { type, st in
            events.append((type, st))
            origOnEvent?(type, st)
        }

        // Default remote next state + toggling with empty/populated queue
        check(!a.remoteNextEnabled && !a.nextTrackEnabled, "remoteNext defaults to false")
        _ = a.load(url: u1, key: "q1", gen: -1, at: 0, rate: 1, restore: false)
        a.setQueue([q1, q2, q3], autoplay: true, sleepAtEnd: false)
        check(!a.nextTrackEnabled, "nextTrack stays false when remoteNextEnabled is false")
        a.setRemoteNextEnabled(true)
        check(a.nextTrackEnabled, "nextTrack true when enabled and next item exists")
        a.setQueue([], autoplay: true, sleepAtEnd: false)
        check(!a.nextTrackEnabled, "nextTrack false when queue empty")

        // nextQueueItem duplicate IDs & wrap-free progression
        a.setQueue([q1, q2, q2, q3], autoplay: true, sleepAtEnd: false)
        check(a.nextQueueItem(after: "q2")?.id == "q3", "nextQueueItem skips duplicate cur ID")
        check(a.nextQueueItem(after: "q3") == nil, "nextQueueItem does not wrap past end")
        check(a.nextQueueItem(after: "missing")?.id == "q1", "nextQueueItem falls back to first when cur missing")

        // Auto-advance on ended() + finishedKeys persistence
        a.setQueue([q1, q2, q3], autoplay: true, sleepAtEnd: false)
        events.removeAll()
        a.selfTestTriggerEnded()
        let persisted1 = UserDefaults.standard.stringArray(forKey: "feedme.audio.finished") ?? []
        let ended1 = events.first { $0.0 == "ended" }?.1
        let adv1 = events.first { $0.0 == "advanced" }?.1
        check(a.currentKey == "q2", "auto-advance moved to q2 (got \(a.currentKey ?? "nil"))")
        check(a.finishedKeys == ["q1"] && persisted1 == ["q1"], "q1 persisted in finishedKeys")
        check(ended1?["finishedId"] as? String == "q1" && ended1?["advancedTo"] as? String == "q2", "ended event reports finishedId and advancedTo")
        check(adv1?["id"] as? String == "q2" && adv1?["reason"] as? String == "ended", "advanced event reports q2/ended")

        // sleepAtEnd stops auto-advance and clears itself
        a.sleep(after: 60)
        a.setSleepAtEnd(true)
        check(a.sleepAtEnd && (a.state()["sleepAtEnd"] as? Bool) == true, "sleepAtEnd exposed in state()")
        events.removeAll()
        a.selfTestTriggerEnded()
        let ended2 = events.first { $0.0 == "ended" }?.1
        check(a.currentKey == "q2" && a.isAtEnd && !a.sleepAtEnd, "sleepAtEnd stopped advance and cleared flag")
        check(ended2?["sleepStopped"] as? Bool == true && ended2?["finishedId"] as? String == "q2", "sleepAtEnd ended event payload")
        check(a.finishedKeys == ["q1", "q2"], "q2 added to finishedKeys")

        // state() keys + ackFinished
        let st = a.state()
        check(st["key"] as? String == "q2" && (st["finished"] as? [String]) == ["q1", "q2"], "state() includes key and finished")
        a.ackFinished(["q1"])
        check(a.finishedKeys == ["q2"] && UserDefaults.standard.stringArray(forKey: "feedme.audio.finished") == ["q2"], "ackFinished clears q1")

        // PocketHandoff.didAdvanceInPocket: paired keeps active & updates pair; audio-only goes idle; foreground carries finishedAudioIds
        PocketHandoff.shared.selfTestPair(audioId: "q1", audioUrl: u1.absoluteString, ytTime: 10, playing: true)
        _ = PocketHandoff.shared.handleAppBackground(webInFullscreenOrPiP: false)
        check(PocketHandoff.shared.isActive, "handoff entered active")
        PocketHandoff.shared.didAdvanceInPocket(to: q2)
        check(PocketHandoff.shared.isActive && PocketHandoff.shared.pair.ytArticleId == "art-2"
              && PocketHandoff.shared.pair.ytVideoId == "vid12345678" && PocketHandoff.shared.pair.audioId == "q2"
              && PocketHandoff.shared.pair.syncOffset == 3 && PocketHandoff.shared.pair.ytTime == 5,
              "didAdvanceInPocket updated paired episode")
        PocketHandoff.shared.didAdvanceInPocket(to: q3)
        check(PocketHandoff.shared.phase == .idle && !PocketHandoff.shared.isActive, "didAdvanceInPocket went idle on audio-only item")
        let fg = PocketHandoff.shared.handleAppForeground(canResumeWeb: true)
        check((fg["finishedAudioIds"] as? [String]) == ["q2"], "non-active foreground carries finishedAudioIds")

        a.ackFinished(["q2"])
        check(a.finishedKeys.isEmpty && (UserDefaults.standard.stringArray(forKey: "feedme.audio.finished") ?? []).isEmpty, "ackFinished clears q2")

        // FeedList enum cases
        check(FeedList(rawValue: "articles") == .articles && FeedList(rawValue: "video") == .video, "FeedList includes articles and video")

        // Bridge contract checks (caps, audio.queue skipping invalid URLs, audio.remoteNext, audio.sleep, audio.ackFinished)
        let br = await js(web, """
            const hasCap = !!(window.native?.caps?.includes('queue'));
            await native.call('audio.queue', {
              items: [
                { id: 'bad1', url: 'javascript:alert(1)' },
                { id: '', url: base + 'episode.m4a' },
                { id: 'bq1', url: base + 'episode.m4a', title: 'BQ1', show: 'BS', at: -5, rate: -1 },
                { id: 'bq2', url: base + 'episode2.m4a', title: 'BQ2', show: 'BS', at: 2, rate: 1.5, ytArticleId: 'a2', ytVideoId: 'vid12345678', syncOffset: 4 }
              ],
              autoplay: true,
              sleepAtEnd: false
            });
            await native.call('audio.remoteNext', { enabled: true });
            await native.call('audio.sleep', { endOfTrack: true, secs: 60 });
            const st1 = await native.call('audio.state', {});
            await native.call('audio.sleep', { secs: 0, endOfTrack: false });
            const st2 = await native.call('audio.state', {});
            await native.call('audio.ackFinished', { ids: ['bq1'] });
            return { hasCap, sleep1: st1.sleepAtEnd, sleep2: st2.sleepAtEnd };
            """, ["base": base]) as? [String: Any] ?? [:]
        check(br["hasCap"] as? Bool == true, "Bridge caps includes queue")
        check(a.queue.map(\.id) == ["bq1", "bq2"] && a.queue.first?.at == 0 && a.queue.first?.rate == 1, "audio.queue skips invalid items and sanitizes values")
        check(a.remoteNextEnabled && br["sleep1"] as? Bool == true && br["sleep2"] as? Bool == false, "audio.remoteNext and audio.sleep endOfTrack")

        log("queue", ["status": bad.isEmpty ? "ok" : "FAILED: " + bad.joined(separator: "; "), "checks": bad.isEmpty ? "all passed" : bad, "queueIds": a.queue.map(\.id)])
    }

    // MARK: helpers

    private static func waitReady(_ web: WKWebView) async {
        _ = await js(web, "for (let i = 0; i < 150 && !S.ready; i++) await new Promise(r => setTimeout(r, 100)); return S.ready;")
    }

    /// Opens `url` through iOS, as a widget or another app would (`xcrun simctl openurl` would ask "Open in Feed Me?"
    /// first), then waits for the page to show it.
    private static func openLink(_ web: WKWebView, _ url: String, until cond: String) async -> Any? {
        let opened = await UIApplication.shared.open(URL(string: url)!)
        NSLog("SELFTEST native-open %@ %@", url, opened ? "opened" : "NOT OPENED")
        return await js(web, """
            let ok = false;
            for (let i = 0; i < 60 && !(ok = !!(\(cond))); i++) await new Promise(r => setTimeout(r, 250));
            return { ok, view: S.view.type, filter: S.settings.filter, selected: S.selectedId, dialogOpen: $('#dlg-add').open, value: $('#add-url').value };
            """)
    }

    private static func playerState(_ web: WKWebView) async -> Any? {
        let page = await js(web, """
            const a = S.articles.get(P.id);
            return { id: P.id, title: a?.title, paused: P.el?.paused, src: P.el?.src, playing: S.settings.playing, done: !!a?.done,
              miniTitle: document.querySelector('#mini-title')?.textContent };
            """)
        return ["page": page ?? NSNull(), "native": AudioEngine.shared.state(), "nativeKey": AudioEngine.shared.currentKey ?? ""]
    }

    private static func js(_ web: WKWebView, _ body: String, _ args: [String: Any] = [:]) async -> Any? {
        do { return try await web.callAsyncJavaScript(body, arguments: args, contentWorld: .page) }
        catch { return ["error": error.localizedDescription] }
    }

    private static func log(_ step: String, _ value: Any?) {
        let v = value ?? NSNull()
        let s = JSONSerialization.isValidJSONObject(v) ? String(data: try! JSONSerialization.data(withJSONObject: v, options: [.sortedKeys]), encoding: .utf8)! : "\(v)"
        NSLog("SELFTEST native-%@ %@", step, s)
    }

    private static func json(_ s: String) -> String {
        String(data: try! JSONSerialization.data(withJSONObject: [s]), encoding: .utf8)!.dropFirst().dropLast().description
    }

    /// Draws a widget view as the Home Screen would (16-point margins) into Documents/widgets/<name>.png.
    private static func render(_ name: String, _ view: some View, _ size: CGSize, padding: CGFloat = 16, dark: Bool = false) {
        let content = view
            .padding(padding)
            .frame(width: size.width, height: size.height)
            .background(Color(uiColor: .systemBackground))
            .clipShape(RoundedRectangle(cornerRadius: padding > 0 ? 22 : 8, style: .continuous))
            .environment(\.colorScheme, dark ? .dark : .light)
        let r = ImageRenderer(content: content)
        r.scale = 3
        guard let png = r.uiImage?.pngData() else { return NSLog("SELFTEST native-widget %@ not drawn", name) }
        let dir = URL.documentsDirectory.appendingPathComponent("widgets", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        try? png.write(to: dir.appendingPathComponent(name + ".png"))
        NSLog("SELFTEST native-widget %@ drawn", name)
    }
}
#endif

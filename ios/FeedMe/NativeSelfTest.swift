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
                                "entryEpisode": entry.episode?.id ?? "", "entryIsLatest": entry.isLatest, "entryPlaying": entry.playing])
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

    private static func cold(_ web: WKWebView) async {
        try? await Task.sleep(for: .seconds(5))
        log(phase ?? "cold", await playerState(web))
        if phase == "cold-resume" {
            // played to the end while the page is frozen in the background: its snapshot still names this one as the
            // newest, so Resume must play the one after it (`next`)
            _ = await js(web, "clearTimeout(snapTimer); widgetSnapshot = () => {}; return 1;")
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
    private static func render(_ name: String, _ view: some View, _ size: CGSize, padding: CGFloat = 16) {
        let content = view
            .padding(padding)
            .frame(width: size.width, height: size.height)
            .background(Color(uiColor: .systemBackground))
            .clipShape(RoundedRectangle(cornerRadius: padding > 0 ? 22 : 8, style: .continuous))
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

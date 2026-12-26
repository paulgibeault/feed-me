import AppIntents
import UIKit
import WidgetKit

// Siri, Shortcuts and Spotlight (App Intents), feedme:// links, links shared with "Add to Feed Me", and the data the
// widgets show. Podcast intents play natively (AudioEngine) and need no page; the others open the app and hand the
// page what to do through the bridge: `native.on('intent', x => …)`, queued until the page says it's ready
// (`intents.ready`). The page in turn sends what the widgets show (`widget.snapshot`).

// MARK: intents that open the app

enum FeedList: String, AppEnum {
    case unread, starred, articles, podcasts, video, shows, today, all

    static let typeDisplayRepresentation: TypeDisplayRepresentation = "List"
    static let caseDisplayRepresentations: [FeedList: DisplayRepresentation] = [
        .unread: DisplayRepresentation(title: "Unread", image: .init(systemName: "tray.full")),
        .starred: DisplayRepresentation(title: "Starred", image: .init(systemName: "star")),
        .articles: DisplayRepresentation(title: "Articles", image: .init(systemName: "doc.text")),
        .podcasts: DisplayRepresentation(title: "Podcasts", image: .init(systemName: "headphones")),
        .video: DisplayRepresentation(title: "Video", image: .init(systemName: "play.rectangle")),
        .shows: DisplayRepresentation(title: "Shows", image: .init(systemName: "square.grid.2x2")),
        .today: DisplayRepresentation(title: "Last 24 Hours", image: .init(systemName: "sun.max")),
        .all: DisplayRepresentation(title: "All Articles", image: .init(systemName: "tray")),
    ]
}

struct OpenListIntent: AppIntent {
    static let title: LocalizedStringResource = "Open List"
    static let description = IntentDescription("Opens Feed Me on your unread or starred articles, your podcasts, the last 24 hours or everything. Unread and All Articles also set the Unread only switch, as tapping it would.")
    static let openAppWhenRun = true

    @Parameter(title: "List", default: .unread)
    var list: FeedList

    static var parameterSummary: some ParameterSummary { Summary("Open \(\.$list)") }

    init() {}
    init(list: FeedList) { self.list = list }

    @MainActor
    func perform() async throws -> some IntentResult {
        IntentInbox.shared.send(["action": "open", "view": list.rawValue])
        return .result()
    }
}

struct AddFeedIntent: AppIntent {
    static let title: LocalizedStringResource = "Add Feed"
    static let description = IntentDescription("Subscribes to a website, blog, newsletter, podcast or YouTube channel by address, or searches by name.")
    static let openAppWhenRun = true

    @Parameter(title: "Feed or address", description: "A show or channel name, or a web address such as a site, podcast link, or YouTube video/channel.",
               inputOptions: String.IntentInputOptions(keyboardType: .default, capitalizationType: .none, autocorrect: false),
               requestValueDialog: "Which site, podcast, or channel?")
    var address: String

    static var parameterSummary: some ParameterSummary { Summary("Add \(\.$address) to Feed Me") }

    init() {}
    init(address: String) { self.address = address }

    @MainActor
    func perform() async throws -> some IntentResult {
        let a = address.trimmingCharacters(in: .whitespacesAndNewlines)
        IntentInbox.shared.send(["action": "add", "url": a, "go": !a.isEmpty])
        return .result()
    }
}

// MARK: podcast intents (declared in WidgetsShared/PlaybackIntents.swift, shared with the widget's buttons)

extension ResumePodcastIntent {
    @MainActor
    func perform() async throws -> some IntentResult {
        guard Podcasts.resume() || Podcasts.playLatest() else { throw PodcastIntentError.nothingToResume }
        return .result()
    }
}

extension PausePodcastIntent {
    @MainActor
    func perform() async throws -> some IntentResult {
        AudioEngine.shared.pause()
        return .result()
    }
}

extension PlayLatestEpisodeIntent {
    @MainActor
    func perform() async throws -> some IntentResult {
        guard Podcasts.playLatest() else { throw PodcastIntentError.noNewEpisode }
        return .result()
    }
}

/// What the podcast intents do: play natively, then tell the page which episode it is, so its player shows it.
@MainActor
enum Podcasts {
    /// The episode in the player, or the last one the app played (after it quit); not one played to the end (Play would
    /// start it over: the intent plays the newest episode instead).
    static func resume() -> Bool {
        let engine = AudioEngine.shared
        if engine.currentKey != nil {
            guard !engine.isAtEnd else { return false }
            engine.play()
            if engine.isNativeGen, !engine.isHandoffOwned, let ep = engine.currentEpisodeInfo() { showInPage(ep) }
            return true
        }
        guard let last = SharedStore.read(PlayerSnapshot.self, SharedStore.playerKey), !last.finished else { return false }
        start(last.episode, rate: last.rate)
        return true
    }

    /// The newest episode the page knows of that hasn't been played.
    static func playLatest() -> Bool {
        guard let page = SharedStore.read(PageSnapshot.self, SharedStore.pageKey) else { return false }
        // not the one just played to the end, which a page frozen in the background hasn't marked played yet
        let engine = AudioEngine.shared, last = SharedStore.read(PlayerSnapshot.self, SharedStore.playerKey)
        let finished = engine.isAtEnd ? engine.currentKey : last?.finished == true ? last?.episode.id : nil
        guard let latest = [page.latest, page.next].compactMap({ $0 }).first(where: { $0.id != finished }) else { return false }
        start(latest, rate: page.rate)
        return true
    }

    private static func start(_ e: EpisodeInfo, rate: Double) {
        AudioEngine.shared.start(e, rate: Float(rate > 0 ? rate : 1))
        showInPage(e)
    }

    /// Tells the page which episode plays, with enough to show it even if the page no longer has its article.
    static func showInPage(_ e: EpisodeInfo) {
        IntentInbox.shared.send(["action": "play", "id": e.id, "episode": [
            "title": e.title, "show": e.show, "url": e.url, "art": e.art ?? "", "position": e.position, "duration": e.duration,
        ]])
    }
}

// MARK: Siri and Spotlight phrases

struct FeedMeShortcuts: AppShortcutsProvider {
    static var appShortcuts: [AppShortcut] {
        AppShortcut(intent: ResumePodcastIntent(), phrases: [
            "Resume my podcast in \(.applicationName)",
            "Continue listening in \(.applicationName)",
            "Resume \(.applicationName)",
        ], shortTitle: "Resume Podcast", systemImageName: "play.circle")
        AppShortcut(intent: PlayLatestEpisodeIntent(), phrases: [
            "Play the latest episode in \(.applicationName)",
            "Play my newest podcast in \(.applicationName)",
        ], shortTitle: "Play Latest Episode", systemImageName: "sparkles")
        AppShortcut(intent: PausePodcastIntent(), phrases: [
            "Pause my podcast in \(.applicationName)",
            "Pause \(.applicationName)",
        ], shortTitle: "Pause Podcast", systemImageName: "pause.circle")
        AppShortcut(intent: OpenListIntent(), phrases: [
            "Open \(\.$list) in \(.applicationName)",
            "Show \(\.$list) in \(.applicationName)",
            "Show my unread articles in \(.applicationName)",
        ], shortTitle: "Open List", systemImageName: "tray.full")
        AppShortcut(intent: AddFeedIntent(), phrases: [
            "Add a feed to \(.applicationName)",
            "Subscribe in \(.applicationName)",
        ], shortTitle: "Add Feed", systemImageName: "plus.circle")
    }

    static let shortcutTileColor: ShortcutTileColor = .orange
}

// MARK: handing things to the page

/// Things for the page to do, kept until it says it's ready (after a launch, reload or crash of its process).
@MainActor
final class IntentInbox {
    static let shared = IntentInbox()
    /// Sends one to the page (the bridge's `emit("intent", …)`).
    var deliver: (([String: Any]) -> Void)?
    private var queue: [[String: Any]] = []
    private var ready = false

    func send(_ x: [String: Any]) {
        if ready, let deliver { deliver(x) } else { queue.append(x) }
    }

    /// The page has registered `native.on('intent')`: it takes what's waiting.
    func pageReady() -> [[String: Any]] {
        ready = true
        defer { queue = [] }
        return queue
    }

    /// A new page is loading; hold things until it's ready.
    func pageGone() { ready = false }
}

@MainActor
enum Shortcuts {
    static let caps = ["intents"]

    /// `feedme://` links and `.opml` files ("Open in Feed Me").
    ///   feedme://add?url=<address>&folder=<optional>   feedme://open/<unread|starred|articles|podcasts|video|shows|today|all>   feedme://article/<id>
    ///   feedme://feed/<id> (a feed's list, as the drawer opens it: the Listening widget's shows; feedme://feed/home is Home)
    ///   feedme://home/<event key> (an article someone sent: its notification opens it in Home)   feedme://home (Home)
    /// feedme://auth-callback belongs to the Home Assistant sign-in sheet, which takes it itself.
    static func open(_ url: URL) {
        if url.isFileURL {
            openImportFile(url)
            return
        }
        guard url.scheme == "feedme" else { return }
        let parts = url.pathComponents.filter { $0 != "/" }
        switch url.host() {
        case "add":
            let q = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems
            let a = q?.first { $0.name == "url" }?.value ?? ""
            let folder = q?.first { $0.name == "folder" }?.value ?? ""
            IntentInbox.shared.send(["action": "add", "url": a, "folder": folder, "go": false])
        case "open":
            if let list = parts.first.flatMap(FeedList.init(rawValue:)) { IntentInbox.shared.send(["action": "open", "view": list.rawValue]) }
        case "article":
            if let id = parts.first, !id.isEmpty { IntentInbox.shared.send(["action": "article", "id": id]) }
        case "feed":
            if let id = parts.first, !id.isEmpty { IntentInbox.shared.send(["action": "feed", "id": id]) }
        case "home": // a share's notification: the item someone sent, in Home (the page waits for it if it isn't there yet)
            IntentInbox.shared.send(["action": "home", "key": parts.first ?? ""])
        default: break
        }
    }

    /// Reads an OPML (or YouTube subscriptions.csv) file opened in Feed Me from Files, Mail, Safari, or Overcast.
    /// Removes the copy iOS placed in Documents/Inbox after reading so imports never accumulate on disk.
    private static func openImportFile(_ url: URL) {
        let scoped = url.startAccessingSecurityScopedResource()
        defer {
            if scoped { url.stopAccessingSecurityScopedResource() }
            if let docs = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask).first {
                let inbox = docs.appendingPathComponent("Inbox", isDirectory: true).standardizedFileURL.path
                if url.standardizedFileURL.path.hasPrefix(inbox + "/") {
                    try? FileManager.default.removeItem(at: url)
                }
            }
        }
        guard let attrs = try? FileManager.default.attributesOfItem(atPath: url.path),
              let size = attrs[.size] as? Int, size > 0 else {
            IntentInbox.shared.send(["action": "toast", "message": "Couldn’t read that file."])
            return
        }
        guard size <= 10 * 1024 * 1024 else {
            IntentInbox.shared.send(["action": "toast", "message": "That file is too large to import (limit 10 MB)."])
            return
        }
        guard let data = try? Data(contentsOf: url),
              let text = String(data: data, encoding: .utf8)
                ?? String(data: data, encoding: .utf16)
                ?? String(data: data, encoding: .windowsCP1252)
                ?? String(data: data, encoding: .isoLatin1),
              !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            IntentInbox.shared.send(["action": "toast", "message": "Couldn’t read text from that OPML file."])
            return
        }
        IntentInbox.shared.send(["action": "import", "text": text, "name": url.lastPathComponent])
    }

    /// Home Screen Quick Actions (long-press the Feed Me icon).
    @discardableResult
    static func performQuickAction(_ type: String) -> Bool {
        switch type {
        case "dev.garage.feedme.quick.add":
            IntentInbox.shared.send(["action": "add", "url": "", "go": false])
            return true
        case "dev.garage.feedme.quick.unread":
            IntentInbox.shared.send(["action": "open", "view": FeedList.unread.rawValue])
            return true
        case "dev.garage.feedme.quick.podcasts":
            IntentInbox.shared.send(["action": "open", "view": FeedList.podcasts.rawValue])
            return true
        default:
            return false
        }
    }

    /// Listens for "Add to Feed Me" (a Darwin notification from the share extension), so a link shared while the app is
    /// on screen (from its own share sheet) is added at once, not only when the app next comes to the front.
    static func listen() {
        guard SharedStore.appGroup != nil else { return } // no share extension without one
        CFNotificationCenterAddObserver(CFNotificationCenterGetDarwinNotifyCenter(), nil, { _, _, _, _, _ in
            Task { @MainActor in Shortcuts.becameActive() }
        }, SharedStore.sharedNotification as CFString, nil, .deliverImmediately)
    }

    /// The app came to the front (or a link was just shared): links shared with "Add to Feed Me" are added, one after
    /// another.
    static func becameActive() {
        for item in SharedStore.takeSharedItems() {
            IntentInbox.shared.send([
                "action": "add",
                "url": item.url,
                "folder": item.folder,
                "isSearch": item.isSearch,
                "go": true,
            ])
        }
    }

    /// Bridge calls for this part: `intents.ready` and `widget.snapshot`. False if the method isn't one of them.
    static func handle(_ method: String, _ args: [String: Any], _ reply: @escaping (Any?, String?) -> Void) -> Bool {
        switch method {
        case "intents.ready":
            reply(IntentInbox.shared.pageReady(), nil)
        case "widget.snapshot":
            guard let data = try? JSONSerialization.data(withJSONObject: args),
                  let snap = try? SharedStore.decoder.decode(PageSnapshot.self, from: data) else { reply(nil, "Bad snapshot"); return true }
            // each widget only when what it shows changed (WidgetKit's reload budget)
            let old = SharedStore.read(PageSnapshot.self, SharedStore.pageKey)
            if SharedStore.write(snap, SharedStore.pageKey) {
                if snap.unreadDiffers(old) { reloadWidgets(WidgetKind.unread) }
                if snap.listeningDiffers(old) { reloadWidgets(WidgetKind.listening) }
            }
            ShowArt.sync(snap.shows) // their pictures, for the Listening widget (it reloads if one is added or removed)
            if let folders = args["folders"] as? [String], let feedUrls = args["feedUrls"] as? [String] {
                SharedStore.write(ShareMeta(folders: folders, feedUrls: feedUrls), SharedStore.shareMetaKey)
            }
            reply(true, nil)
        default:
            return false
        }
        return true
    }

    /// Only when there are widgets to reload (an App Group); throttled per kind, as the page can send often.
    static func reloadWidgets(_ kinds: String...) {
        guard SharedStore.group != nil else { return }
        for kind in kinds where pending.insert(kind).inserted {
            Task { @MainActor in
                try? await Task.sleep(for: .seconds(1))
                pending.remove(kind)
                WidgetCenter.shared.reloadTimelines(ofKind: kind)
            }
        }
    }
    private static var pending = Set<String>()
}

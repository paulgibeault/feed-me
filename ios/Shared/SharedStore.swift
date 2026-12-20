import Foundation

/// What the app shares with its widgets and its share extension (this folder is compiled into all three).
///
/// They share through the App Group named by `FeedMeAppGroup` in each Info.plist (`FEEDME_APP_GROUP`, set when
/// `FEEDME_EXTENSIONS = YES` in Config/Base.xcconfig). Without one (a free personal team) the extensions aren't in the
/// app at all, and the app keeps the same data in its own UserDefaults, which Siri and Shortcuts (run by the app) use.
enum SharedStore {
    static let appGroup: String? = {
        let g = Bundle.main.object(forInfoDictionaryKey: "FeedMeAppGroup") as? String ?? ""
        return g.isEmpty || g.hasPrefix("$(") ? nil : g
    }()
    /// The App Group's defaults, nil without one.
    static let group: UserDefaults? = appGroup.flatMap { UserDefaults(suiteName: $0) }
    static var defaults: UserDefaults { group ?? .standard }

    /// The group's folder (widget artwork lives here), nil without one.
    static var container: URL? {
        appGroup.flatMap { FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: $0) }
    }
    /// The episode artwork the Listening widget shows, written by the app (AudioEngine) as a small JPEG.
    static var artworkFile: URL? { container?.appendingPathComponent("Library/Caches/episode-art.jpg") }

    static let pageKey = "feedme.shared.page"       // PageSnapshot: what the page knows (counts, headlines, newest episode)
    static let playerKey = "feedme.shared.player"   // PlayerSnapshot: the episode in the player

    static func read<T: Decodable>(_ type: T.Type, _ key: String, from d: UserDefaults = defaults) -> T? {
        guard let data = d.data(forKey: key) else { return nil }
        return try? decoder.decode(T.self, from: data)
    }

    /// Writes `value` (nil removes it). Returns whether anything changed, so callers only reload widgets when it did.
    @discardableResult
    static func write<T: Encodable & Equatable & Decodable>(_ value: T?, _ key: String, to d: UserDefaults = defaults) -> Bool {
        guard read(T.self, key, from: d) != value else { return false }
        if let value, let data = try? encoder.encode(value) { d.set(data, forKey: key) } else { d.removeObject(forKey: key) }
        return true
    }

    // MARK: links shared to Feed Me (the share extension adds, the app takes them)
    //
    // Two processes, so no read-modify-write of one list: each link is its own file in the group's folder, written
    // whole (atomically) by the extension and removed by the app once it has it. The name orders them: the time in
    // milliseconds, then a random part.

    static var inbox: URL? { container?.appendingPathComponent("Library/Shared links", isDirectory: true) }
    static let inboxLimit = 10
    /// Posted (Darwin notification) by the extension after it shares a link, so an app on screen adds it at once.
    static var sharedNotification: String { (appGroup ?? "feedme") + ".shared-link" }

    /// A link or search query shared from the "Add to Feed Me" share extension.
    struct SharedItem: Codable, Equatable, Sendable {
        var url: String
        var folder: String = ""
        var title: String = ""
        var isSearch: Bool = false
    }

    /// Returns false when there's nowhere to keep it (no App Group).
    static func share(_ url: URL, folder: String = "", title: String = "", isSearch: Bool = false) -> Bool {
        shareItem(SharedItem(url: url.absoluteString, folder: folder, title: title, isSearch: isSearch))
    }

    /// Queues a plain search query (e.g. shared text without a URL) for Feed Me's Add Feed search.
    static func shareSearch(_ query: String, folder: String = "") -> Bool {
        let q = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !q.isEmpty else { return false }
        return shareItem(SharedItem(url: q, folder: folder, title: q, isSearch: true))
    }

    private static func shareItem(_ item: SharedItem) -> Bool {
        guard let dir = inbox else { return false }
        let fm = FileManager.default
        try? fm.createDirectory(at: dir, withIntermediateDirectories: true)
        // shared twice before the app took it: once is enough (update if folder changed)
        let pending = inboxFiles(dir).compactMap { decodeInboxFile($0) }
        if pending.contains(where: { $0.url == item.url && $0.folder == item.folder && $0.isSearch == item.isSearch }) {
            notifyShared(); return true
        }
        let name = String(format: "%013.0f-%@.json", Date().timeIntervalSince1970 * 1000, UUID().uuidString)
        guard let data = try? encoder.encode(item),
              (try? data.write(to: dir.appendingPathComponent(name), options: .atomic)) != nil else { return false }
        // keep the newest few, should the app not be opened for a long time
        let old = inboxFiles(dir).dropLast(inboxLimit)
        old.forEach { try? fm.removeItem(at: $0) }
        notifyShared()
        return true
    }

    private static func notifyShared() {
        CFNotificationCenterPostNotification(CFNotificationCenterGetDarwinNotifyCenter(),
                                             CFNotificationName(sharedNotification as CFString), nil, nil, true)
    }

    /// The links/items waiting, oldest first; each is removed as it's taken.
    static func takeSharedItems() -> [SharedItem] {
        guard let dir = inbox else { return [] }
        return inboxFiles(dir).compactMap { f in
            defer { try? FileManager.default.removeItem(at: f) }
            return decodeInboxFile(f)
        }
    }

    /// The links waiting, oldest first; each is removed as it's taken.
    static func takeShared() -> [String] {
        takeSharedItems().map(\.url)
    }

    private static func decodeInboxFile(_ f: URL) -> SharedItem? {
        guard let data = try? Data(contentsOf: f), !data.isEmpty else { return nil }
        if f.pathExtension == "json", let item = try? decoder.decode(SharedItem.self, from: data), !item.url.isEmpty {
            return item
        }
        if let s = String(data: data, encoding: .utf8)?.trimmingCharacters(in: .whitespacesAndNewlines), !s.isEmpty {
            return SharedItem(url: s)
        }
        return nil
    }

    private static func inboxFiles(_ dir: URL) -> [URL] {
        let names = (try? FileManager.default.contentsOfDirectory(atPath: dir.path)) ?? []
        return names.filter { $0.hasSuffix(".txt") || $0.hasSuffix(".json") }.sorted().map { dir.appendingPathComponent($0) }
    }

    // dates as the page sends them: milliseconds since 1970
    static let decoder: JSONDecoder = { let d = JSONDecoder(); d.dateDecodingStrategy = .millisecondsSince1970; return d }()
    static let encoder: JSONEncoder = { let e = JSONEncoder(); e.dateEncodingStrategy = .millisecondsSince1970; return e }()
}

/// A podcast episode, as the page names it: `id` is its article id (the player's and the downloads' key).
struct EpisodeInfo: Codable, Hashable, Sendable {
    var id: String
    var title: String
    var show: String
    var url: String
    var art: String?
    var position: Double = 0
    var duration: Double = 0

    /// Seconds left, or nil when the length isn't known yet.
    var remaining: Double? { duration > 0 ? max(0, duration - position) : nil }
}

struct Headline: Codable, Hashable, Sendable, Identifiable {
    var id: String
    var title: String
    var source: String
    var date: Date
}

/// What the page tells the app after its lists change (`widget.snapshot` in the bridge).
struct PageSnapshot: Codable, Equatable, Sendable {
    var unread = 0
    var starred = 0
    /// The newest unread articles, newest first (a few).
    var headlines: [Headline] = []
    /// The newest episode not played yet.
    var latest: EpisodeInfo?
    /// The one after it, for when `latest` has just been played to the end while the page was frozen (its snapshot
    /// still names it).
    var next: EpisodeInfo?
    /// The page's playback speed.
    var rate: Double = 1
    /// Existing folder names, for the "Add to Feed Me" share extension's folder picker.
    var folders: [String] = []
    /// Subscribed feed and site URLs, so the share extension can show "Already subscribed".
    var subscribedUrls: [String] = []

    init(unread: Int = 0, starred: Int = 0, headlines: [Headline] = [], latest: EpisodeInfo? = nil, next: EpisodeInfo? = nil,
         rate: Double = 1, folders: [String] = [], subscribedUrls: [String] = []) {
        self.unread = unread; self.starred = starred; self.headlines = headlines
        self.latest = latest; self.next = next; self.rate = rate
        self.folders = folders; self.subscribedUrls = subscribedUrls
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        unread = try c.decodeIfPresent(Int.self, forKey: .unread) ?? 0
        starred = try c.decodeIfPresent(Int.self, forKey: .starred) ?? 0
        headlines = try c.decodeIfPresent([Headline].self, forKey: .headlines) ?? []
        latest = try c.decodeIfPresent(EpisodeInfo.self, forKey: .latest)
        next = try c.decodeIfPresent(EpisodeInfo.self, forKey: .next)
        rate = try c.decodeIfPresent(Double.self, forKey: .rate) ?? 1
        folders = try c.decodeIfPresent([String].self, forKey: .folders) ?? []
        subscribedUrls = try c.decodeIfPresent([String].self, forKey: .subscribedUrls) ?? []
    }
}

/// The episode in the app's player (AudioEngine), kept after the app quits so Siri and the widget can resume it.
struct PlayerSnapshot: Codable, Equatable, Sendable {
    var episode: EpisodeInfo
    var playing = false
    var finished = false
    var rate: Double = 1
}

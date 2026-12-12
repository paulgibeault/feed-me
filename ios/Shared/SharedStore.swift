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

    /// Returns false when there's nowhere to keep it (no App Group).
    static func share(_ url: URL) -> Bool {
        guard let dir = inbox else { return false }
        let fm = FileManager.default
        try? fm.createDirectory(at: dir, withIntermediateDirectories: true)
        // shared twice before the app took it: once is enough
        let pending = inboxFiles(dir).compactMap { try? String(contentsOf: $0, encoding: .utf8) }
        if pending.contains(url.absoluteString) { notifyShared(); return true }
        let name = String(format: "%013.0f-%@.txt", Date().timeIntervalSince1970 * 1000, UUID().uuidString)
        guard (try? Data(url.absoluteString.utf8).write(to: dir.appendingPathComponent(name), options: .atomic)) != nil else { return false }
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

    /// The links waiting, oldest first; each is removed as it's taken.
    static func takeShared() -> [String] {
        guard let dir = inbox else { return [] }
        return inboxFiles(dir).compactMap { f in
            defer { try? FileManager.default.removeItem(at: f) }
            return (try? String(contentsOf: f, encoding: .utf8)).flatMap { $0.isEmpty ? nil : $0 }
        }
    }

    private static func inboxFiles(_ dir: URL) -> [URL] {
        let names = (try? FileManager.default.contentsOfDirectory(atPath: dir.path)) ?? []
        return names.filter { $0.hasSuffix(".txt") }.sorted().map { dir.appendingPathComponent($0) }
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
}

/// The episode in the app's player (AudioEngine), kept after the app quits so Siri and the widget can resume it.
struct PlayerSnapshot: Codable, Equatable, Sendable {
    var episode: EpisodeInfo
    var playing = false
    var finished = false
    var rate: Double = 1
}

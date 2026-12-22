import CryptoKit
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
    /// The shows' artwork (the Listening widget's grid), written by the app (ShowArt) as small square JPEGs.
    static var showArtDir: URL? { container?.appendingPathComponent("Library/Caches/show-art", isDirectory: true) }
    /// One show's artwork. Named by the feed and its picture's address, so a new picture is a new file and the widget
    /// never shows the old one under a new address.
    static func showArtFile(_ show: ShowInfo) -> URL? {
        guard let art = show.art, !art.isEmpty, let dir = showArtDir else { return nil }
        let h = SHA256.hash(data: Data((show.id + "\n" + art).utf8)).prefix(12).map { String(format: "%02x", $0) }.joined()
        return dir.appendingPathComponent(h + ".jpg")
    }

    static let pageKey = "feedme.shared.page"       // PageSnapshot: what the page knows (counts, headlines, newest episode)
    static let playerKey = "feedme.shared.player"   // PlayerSnapshot: the episode in the player
    static let shareMetaKey = "feedme.shared.share" // ShareMeta: folder names & subscribed feed URLs for the share sheet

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
        // If already queued with identical folder/mode, just re-notify; if folder changed, replace the prior entry
        // so Feed Me doesn't attempt to subscribe twice and show a duplicate error.
        let existing = inboxFiles(dir)
        for file in existing {
            guard let prev = decodeInboxFile(file), prev.url == item.url, prev.isSearch == item.isSearch else { continue }
            if prev.folder == item.folder {
                notifyShared(); return true
            }
            try? fm.removeItem(at: file)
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

// The App Group's data contract (#50). The app, its widgets and its share extension can be different versions for a
// while (a widget can hold a snapshot written before an update), and the page writes what the app stores. So every
// type here decodes leniently: a missing or mistyped field takes its default, and only a missing `id` (nothing to show
// or play without one) rejects that one value, never the snapshot it is in (`Lossy`). `v` is the format's version,
// written with every value: 1 today; one stored before it existed has none and is read as 1. A change a reader must
// know about bumps it; adding a field with a default doesn't.
enum SharedFormat {
    static let version = 1
}

/// Decodes a value, or nil where it doesn't decode: one bad headline or episode doesn't reject the whole snapshot.
struct Lossy<T: Decodable>: Decodable {
    let value: T?
    init(from decoder: Decoder) throws { value = try? T(from: decoder) }
}

extension KeyedDecodingContainer {
    /// The value under `key`, or nil when it's missing, null or doesn't decode.
    /// (Through the container, not `Lossy`: a Date must go through the decoder's date strategy, milliseconds here;
    /// `Date(from:)` called directly would read seconds since 2001.)
    func lenient<T: Decodable>(_ type: T.Type, _ key: Key) -> T? {
        guard let v = try? decodeIfPresent(T.self, forKey: key) else { return nil }
        return v
    }
    /// The array under `key`, without the elements that don't decode ([] when it's missing or not an array).
    func lenientArray<T: Decodable>(_ type: T.Type, _ key: Key) -> [T] {
        guard let a = try? decodeIfPresent([Lossy<T>].self, forKey: key) else { return [] }
        return a.compactMap(\.value)
    }
}

/// A podcast episode, as the page names it: `id` is its article id (the player's and the downloads' key).
struct EpisodeInfo: Codable, Hashable, Sendable {
    var v = SharedFormat.version
    var id: String
    var title: String
    var show: String
    var url: String
    var art: String?
    var position: Double = 0
    var duration: Double = 0

    /// Seconds left, or nil when the length isn't known yet.
    var remaining: Double? { duration > 0 ? max(0, duration - position) : nil }

    init(id: String, title: String, show: String, url: String, art: String? = nil, position: Double = 0, duration: Double = 0) {
        self.id = id; self.title = title; self.show = show; self.url = url; self.art = art; self.position = position; self.duration = duration
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        v = c.lenient(Int.self, .v) ?? SharedFormat.version
        id = try c.decode(String.self, forKey: .id)
        title = c.lenient(String.self, .title) ?? ""
        show = c.lenient(String.self, .show) ?? ""
        url = c.lenient(String.self, .url) ?? ""
        art = c.lenient(String.self, .art).flatMap { $0.isEmpty ? nil : $0 }
        position = c.lenient(Double.self, .position) ?? 0
        duration = c.lenient(Double.self, .duration) ?? 0
    }
}

struct Headline: Codable, Hashable, Sendable, Identifiable {
    var v = SharedFormat.version
    var id: String
    var title: String
    var source: String
    var date: Date

    init(id: String, title: String, source: String, date: Date) {
        self.id = id; self.title = title; self.source = source; self.date = date
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        v = c.lenient(Int.self, .v) ?? SharedFormat.version
        id = try c.decode(String.self, forKey: .id)
        title = c.lenient(String.self, .title) ?? ""
        source = c.lenient(String.self, .source) ?? ""
        date = c.lenient(Date.self, .date) ?? Date(timeIntervalSince1970: 0)
    }
}

/// What the page tells the app after its lists change (`widget.snapshot` in the bridge).
/// Kept lean for the memory-constrained Widget Extension; share-sheet metadata lives in `ShareMeta`.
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
    /// Podcasts and video channels (a few), for the Listening widget's grid when nothing has played for a while:
    /// priority first, then most unread, then most recent.
    var shows: [ShowInfo] = []
}

extension PageSnapshot {
    /// Every key may be missing (a snapshot stored by an older version has no `shows`), and a headline, episode or show
    /// that doesn't decode is left out rather than rejecting the snapshot.
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        unread = c.lenient(Int.self, .unread) ?? 0
        starred = c.lenient(Int.self, .starred) ?? 0
        headlines = c.lenientArray(Headline.self, .headlines)
        latest = c.lenient(EpisodeInfo.self, .latest)
        next = c.lenient(EpisodeInfo.self, .next)
        rate = c.lenient(Double.self, .rate) ?? 1
        shows = c.lenientArray(ShowInfo.self, .shows)
    }

    /// What the Unread widget shows changed.
    func unreadDiffers(_ o: PageSnapshot?) -> Bool { o == nil || unread != o!.unread || starred != o!.starred || headlines != o!.headlines }
    /// What the Listening widget shows changed.
    func listeningDiffers(_ o: PageSnapshot?) -> Bool { o == nil || latest != o!.latest || next != o!.next || rate != o!.rate || shows != o!.shows }
}

/// A podcast or video channel the person follows (`id` is the page's feed id; `feedme://feed/<id>` opens it).
struct ShowInfo: Codable, Hashable, Sendable, Identifiable {
    var id: String
    var title: String
    /// "podcast" or "video"
    var kind: String = "podcast"
    var unread = 0
    /// Its picture: a web address, or the app's own `feedme-img://` copy of the site's icon.
    var art: String?
    var priority = false

    var isVideo: Bool { kind == "video" }

    init(id: String, title: String, kind: String = "podcast", unread: Int = 0, art: String? = nil, priority: Bool = false) {
        self.id = id; self.title = title; self.kind = kind; self.unread = unread; self.art = art; self.priority = priority
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(String.self, forKey: .id)
        title = c.lenient(String.self, .title) ?? ""
        kind = c.lenient(String.self, .kind) ?? "podcast"
        unread = c.lenient(Int.self, .unread) ?? 0
        art = c.lenient(String.self, .art).flatMap { $0.isEmpty ? nil : $0 }
        priority = c.lenient(Bool.self, .priority) ?? false
    }
}

/// Stored separately from `PageSnapshot` so folder/subscription updates never burn WidgetKit reload budget or bloat
/// widget memory.
struct ShareMeta: Codable, Equatable, Sendable {
    var v = SharedFormat.version
    /// Existing folder names, for the "Add to Feed Me" share extension's folder picker.
    var folders: [String] = []
    /// Subscribed feed URLs only (not root site URLs), so the share sheet can detect already-followed feeds without
    /// blocking a second feed on the same domain.
    var feedUrls: [String] = []

    init(folders: [String] = [], feedUrls: [String] = []) { self.folders = folders; self.feedUrls = feedUrls }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        v = c.lenient(Int.self, .v) ?? SharedFormat.version
        folders = c.lenientArray(String.self, .folders)
        feedUrls = c.lenientArray(String.self, .feedUrls)
    }
}

/// The episode in the app's player (AudioEngine), kept after the app quits so Siri and the widget can resume it.
struct PlayerSnapshot: Codable, Equatable, Sendable {
    var episode: EpisodeInfo
    var playing = false
    var finished = false
    var rate: Double = 1
    /// When it last played: now while it plays, the moment it paused once paused. After two hours the Listening
    /// widget shows the grid of shows instead (nil in a snapshot stored by an older version).
    var updated: Date?

    init(episode: EpisodeInfo, playing: Bool = false, finished: Bool = false, rate: Double = 1, updated: Date? = nil) {
        self.episode = episode; self.playing = playing; self.finished = finished; self.rate = rate; self.updated = updated
    }

    /// Leniently, as the types above: only the episode is needed.
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        episode = try c.decode(EpisodeInfo.self, forKey: .episode)
        playing = c.lenient(Bool.self, .playing) ?? false
        finished = c.lenient(Bool.self, .finished) ?? false
        rate = c.lenient(Double.self, .rate) ?? 1
        updated = c.lenient(Date.self, .updated)
    }

    /// Equal apart from `updated`: whether anything the widgets show changed.
    func sameShown(_ o: PlayerSnapshot?) -> Bool {
        guard var o else { return false }
        o.updated = updated
        return o == self
    }
}

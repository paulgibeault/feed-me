import Foundation
import WidgetKit

/// The widgets' kinds and entries, built from what the app shares (SharedStore). Compiled into the widget extension
/// and the app: the app reloads the widgets when this data changes, and its Debug self-test checks the entries.
enum WidgetKind {
    static let listening = "FeedMeListening"
    static let unread = "FeedMeUnread"
}

/// Feed Me's links into itself (handled by the app, FeedMe/Shortcuts.swift).
enum FeedMeLink {
    static func list(_ name: String) -> URL { URL(string: "feedme://open/\(name)")! }
    static func article(_ id: String) -> URL {
        URL(string: "feedme://article/" + (id.addingPercentEncoding(withAllowedCharacters: .alphanumerics) ?? ""))!
    }
    /// A feed's own list, as tapping it in the drawer shows it.
    static func feed(_ id: String) -> URL {
        URL(string: "feedme://feed/" + (id.addingPercentEncoding(withAllowedCharacters: .alphanumerics) ?? ""))!
    }
}

/// A show in the Listening widget's grid, with its picture (from the App Group, the app fetched it).
struct ShowTile: Hashable, Sendable, Identifiable {
    var show: ShowInfo
    var artwork: Data?
    var id: String { show.id }
}

struct ListeningEntry: TimelineEntry, Sendable {
    var date: Date
    var episode: EpisodeInfo?
    var playing = false
    /// The newest episode not heard yet, rather than the one in the player.
    var isLatest = false
    var artwork: Data?
    /// Nothing has played for two hours (or ever): the Home Screen sizes show these shows instead, with `episode` in
    /// the first tile. Empty while listening and when there are no shows (the episode view, as before). The Lock
    /// Screen sizes always show the episode.
    var shows: [ShowTile] = []

    /// After this long without playing, the widget turns to the shows.
    static let idle: TimeInterval = 2 * 3600

    var showsGrid: Bool { !shows.isEmpty }

    var progress: Double {
        guard let e = episode, e.duration > 0 else { return 0 }
        return min(1, max(0, e.position / e.duration))
    }

    /// When the player last played (or paused), if that's under two hours before `date`; nil otherwise, or with
    /// nothing in the player.
    static func lastActive(_ player: PlayerSnapshot?, at date: Date) -> Date? {
        guard let p = player, !p.finished, let t = p.updated, date.timeIntervalSince(t) < idle else { return nil }
        return t
    }

    /// `showArt` reads a show's picture (the App Group's copy the app made).
    static func make(page: PageSnapshot?, player: PlayerSnapshot?, artwork: Data?, date: Date = .now,
                     showArt: (ShowInfo) -> Data? = { _ in nil }) -> ListeningEntry {
        var entry: ListeningEntry
        if let p = player, !p.finished {
            entry = ListeningEntry(date: date, episode: p.episode, playing: p.playing, artwork: artwork)
        } else if let latest = page?.latest {
            entry = ListeningEntry(date: date, episode: latest, isLatest: true)
        } else {
            entry = ListeningEntry(date: date)
        }
        guard lastActive(player, at: date) == nil, let shows = page?.shows, !shows.isEmpty else { return entry }
        entry.playing = false // "playing" left behind by a player iOS stopped long ago
        entry.shows = shows.map { ShowTile(show: $0, artwork: showArt($0)) }
        // the newest episode has no artwork of its own here: its show's, when it's one of them
        if entry.isLatest, entry.artwork == nil, let e = entry.episode {
            entry.artwork = entry.shows.first { $0.show.title == e.show && $0.artwork != nil }?.artwork
        }
        return entry
    }

    static func current(date: Date = .now) -> ListeningEntry {
        let (page, player) = stored()
        return make(page: page, player: player, artwork: storedArtwork(), date: date, showArt: storedShowArt)
    }

    /// The entries until the widget next reloads: now, and, when paused, the shows two hours after the pause, so the
    /// widget turns to them on time without the app. (While playing, the half-hourly refresh sees the newer time; a
    /// player iOS stopped while "playing" turns at the first refresh after two hours.)
    static func timeline(now: Date = .now, page: PageSnapshot?, player: PlayerSnapshot?, artwork: Data?,
                         showArt: (ShowInfo) -> Data? = { _ in nil }) -> [ListeningEntry] {
        var entries = [make(page: page, player: player, artwork: artwork, date: now, showArt: showArt)]
        if let t = lastActive(player, at: now), player?.playing == false, !(page?.shows.isEmpty ?? true) {
            entries.append(make(page: page, player: player, artwork: artwork, date: t.addingTimeInterval(idle), showArt: showArt))
        }
        return entries
    }

    static func currentTimeline(now: Date = .now) -> [ListeningEntry] {
        let (page, player) = stored()
        return timeline(now: now, page: page, player: player, artwork: storedArtwork(), showArt: storedShowArt)
    }

    private static func stored() -> (PageSnapshot?, PlayerSnapshot?) {
        (SharedStore.read(PageSnapshot.self, SharedStore.pageKey), SharedStore.read(PlayerSnapshot.self, SharedStore.playerKey))
    }
    private static func storedArtwork() -> Data? { SharedStore.artworkFile.flatMap { try? Data(contentsOf: $0) } }
    private static func storedShowArt(_ s: ShowInfo) -> Data? { SharedStore.showArtFile(s).flatMap { try? Data(contentsOf: $0) } }

    /// Placeholder and gallery preview: made-up, never anyone's real show.
    static let sample = ListeningEntry(
        date: .now,
        episode: EpisodeInfo(id: "sample", title: "Why Bread Rises: A Short History of Yeast", show: "The Kitchen Hour",
                             url: "", position: 1260, duration: 2940),
        playing: false)

    /// Made-up shows only (App Store guideline 5.2: no real publishers or shows), as in scripts/store-demo.py.
    static let sampleShows: [ShowInfo] = [
        ShowInfo(id: "s-kitchen", title: "The Kitchen Hour", kind: "podcast", unread: 3, priority: true),
        ShowInfo(id: "s-trails", title: "Quiet Trails", kind: "video", unread: 5),
        ShowInfo(id: "s-sky", title: "Sky Watch Weekly", kind: "podcast", unread: 2),
        ShowInfo(id: "s-workshop", title: "Small Workshop", kind: "video", unread: 1),
        ShowInfo(id: "s-garden", title: "Garden Notes Radio", kind: "podcast", unread: 4),
        ShowInfo(id: "s-strings", title: "Practice Room", kind: "video", unread: 12),
        ShowInfo(id: "s-maps", title: "Paper Maps", kind: "podcast", unread: 0),
        ShowInfo(id: "s-trains", title: "Night Train Stories", kind: "podcast", unread: 0),
    ]

    /// The gallery's second look: the shows, with the sample episode to resume.
    static let sampleShowsEntry: ListeningEntry = {
        var e = sample
        e.shows = sampleShows.map { ShowTile(show: $0) }
        return e
    }()
}

struct UnreadEntry: TimelineEntry, Sendable {
    var date: Date
    var unread = 0
    var starred = 0
    var headlines: [Headline] = []
    /// The page has never shared anything (the app hasn't been opened since the widget was added).
    var empty = false

    static func make(page: PageSnapshot?, date: Date = .now) -> UnreadEntry {
        guard let page else { return UnreadEntry(date: date, empty: true) }
        return UnreadEntry(date: date, unread: page.unread, starred: page.starred, headlines: page.headlines)
    }

    static func current(date: Date = .now) -> UnreadEntry {
        make(page: SharedStore.read(PageSnapshot.self, SharedStore.pageKey), date: date)
    }

    static let sample = UnreadEntry(date: .now, unread: 42, starred: 3, headlines: [
        Headline(id: "s1", title: "A new way to grow tomatoes on a balcony", source: "Garden Notes", date: .now.addingTimeInterval(-1800)),
        Headline(id: "s2", title: "The quiet comeback of the paper map", source: "Field Journal", date: .now.addingTimeInterval(-5400)),
        Headline(id: "s3", title: "Ten minutes a day: what learning an instrument as an adult is like", source: "Practice Room", date: .now.addingTimeInterval(-9000)),
        Headline(id: "s4", title: "How the night train came back", source: "Slow Travel", date: .now.addingTimeInterval(-14000)),
        Headline(id: "s5", title: "Reading the weather from clouds", source: "Sky Watch", date: .now.addingTimeInterval(-20000)),
    ])
}

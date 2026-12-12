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
}

struct ListeningEntry: TimelineEntry, Sendable {
    var date: Date
    var episode: EpisodeInfo?
    var playing = false
    /// The newest episode not heard yet, rather than the one in the player.
    var isLatest = false
    var artwork: Data?

    var progress: Double {
        guard let e = episode, e.duration > 0 else { return 0 }
        return min(1, max(0, e.position / e.duration))
    }

    static func make(page: PageSnapshot?, player: PlayerSnapshot?, artwork: Data?, date: Date = .now) -> ListeningEntry {
        if let p = player, !p.finished {
            return ListeningEntry(date: date, episode: p.episode, playing: p.playing, artwork: artwork)
        }
        if let latest = page?.latest { return ListeningEntry(date: date, episode: latest, isLatest: true) }
        return ListeningEntry(date: date)
    }

    static func current(date: Date = .now) -> ListeningEntry {
        make(page: SharedStore.read(PageSnapshot.self, SharedStore.pageKey),
             player: SharedStore.read(PlayerSnapshot.self, SharedStore.playerKey),
             artwork: SharedStore.artworkFile.flatMap { try? Data(contentsOf: $0) }, date: date)
    }

    /// Placeholder and gallery preview: made-up, never anyone's real show.
    static let sample = ListeningEntry(
        date: .now,
        episode: EpisodeInfo(id: "sample", title: "Why Bread Rises: A Short History of Yeast", show: "The Kitchen Hour",
                             url: "", position: 1260, duration: 2940),
        playing: false)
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

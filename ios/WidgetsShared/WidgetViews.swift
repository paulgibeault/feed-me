import AppIntents
import SwiftUI
import WidgetKit

// The widgets' views. They take the family as a value (the widget passes its environment's) so the app's Debug
// self-test can draw them too.

extension Color {
    /// The orange of Feed Me's icon.
    static let feedMe = Color(red: 0.85, green: 0.36, blue: 0.16)
}

// MARK: Listening: the episode in the player, or the newest one, with play/pause

struct ListeningView: View {
    var entry: ListeningEntry
    var family: WidgetFamily

    var body: some View {
        content
            .widgetURL(entry.episode.map { FeedMeLink.article($0.id) } ?? FeedMeLink.list("podcasts"))
            .containerBackground(for: .widget) { Color(uiColor: .systemBackground) }
    }

    @ViewBuilder private var content: some View {
        if let e = entry.episode {
            switch family {
            case .accessoryCircular:
                Gauge(value: entry.progress) { Image(systemName: entry.playing ? "waveform" : "headphones") }
                    .gaugeStyle(.accessoryCircularCapacity)
                    .accessibilityLabel(Text(e.title))
            case .accessoryRectangular:
                VStack(alignment: .leading, spacing: 1) {
                    Label { Text(status(e)) } icon: { Image(systemName: "headphones") }
                        .font(.caption2.weight(.semibold))
                    Text(e.title).font(.headline).lineLimit(2).privacySensitive()
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            case .accessoryInline:
                Label { Text(e.title).privacySensitive() } icon: { Image(systemName: "headphones") }
            case .systemMedium, .systemLarge, .systemExtraLarge:
                HStack(alignment: .top, spacing: 14) {
                    artwork(size: 110)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(status(e)).font(.caption.weight(.semibold)).foregroundStyle(Color.feedMe)
                        Text(e.title).font(.headline).lineLimit(2).layoutPriority(1)
                        Text(e.show).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                        Spacer(minLength: 2)
                        HStack(spacing: 12) {
                            if e.duration > 0 { progressBar } else { Spacer() }
                            playButton(size: 34)
                        }
                    }
                }
            default:
                VStack(alignment: .leading, spacing: 2) {
                    HStack(alignment: .top) {
                        artwork(size: 44)
                        Spacer(minLength: 4)
                        playButton(size: 40)
                    }
                    Spacer(minLength: 4)
                    Text(status(e)).font(.caption2.weight(.semibold)).foregroundStyle(Color.feedMe).lineLimit(1)
                    Text(e.title).font(.subheadline.weight(.semibold)).lineLimit(2).layoutPriority(1)
                    Text(e.show).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                }
            }
        } else {
            switch family {
            case .accessoryCircular:
                ZStack { AccessoryWidgetBackground(); Image(systemName: "headphones").font(.title2) }
            case .accessoryInline:
                Label("No podcast playing", systemImage: "headphones")
            case .accessoryRectangular:
                VStack(alignment: .leading) {
                    Label("Feed Me", systemImage: "headphones").font(.caption2.weight(.semibold))
                    Text("No podcast yet").font(.headline)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            default:
                VStack(alignment: .leading, spacing: 4) {
                    Image(systemName: "headphones").font(.title).foregroundStyle(Color.feedMe)
                    Spacer(minLength: 4)
                    Text("No podcast yet").font(.headline)
                    Text("Subscribe to a podcast in Feed Me and it shows up here.").font(.caption).foregroundStyle(.secondary)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
            }
        }
    }

    /// Drawn rather than a ProgressView, which needs UIKit, so the self-test can draw it too.
    private var progressBar: some View {
        GeometryReader { g in
            ZStack(alignment: .leading) {
                Capsule().fill(Color.secondary.opacity(0.25))
                Capsule().fill(Color.feedMe).frame(width: max(4, g.size.width * entry.progress))
            }
        }
        .frame(height: 4)
        .accessibilityElement()
        .accessibilityLabel(Text("Progress"))
        .accessibilityValue(Text(entry.progress, format: .percent.precision(.fractionLength(0))))
    }

    private func status(_ e: EpisodeInfo) -> String {
        if entry.playing { return String(localized: "Playing") }
        if entry.isLatest { return String(localized: "New episode") }
        guard let left = e.remaining, e.position > 0 else { return String(localized: "Paused") }
        return String(localized: "\(Self.minutes(left)) left")
    }

    static func minutes(_ s: Double) -> String {
        Duration.seconds(max(60, s)).formatted(.units(allowed: [.hours, .minutes], width: .abbreviated))
    }

    @ViewBuilder private func playButton(size: CGFloat) -> some View {
        Group {
            if entry.playing {
                Button(intent: PausePodcastIntent()) { buttonLabel("pause.fill", size) }
                    .accessibilityLabel(Text("Pause"))
            } else if entry.isLatest {
                Button(intent: PlayLatestEpisodeIntent()) { buttonLabel("play.fill", size) }
                    .accessibilityLabel(Text("Play"))
            } else {
                Button(intent: ResumePodcastIntent()) { buttonLabel("play.fill", size) }
                    .accessibilityLabel(Text("Resume"))
            }
        }
        .buttonStyle(.plain)
    }

    private func buttonLabel(_ symbol: String, _ size: CGFloat) -> some View {
        Image(systemName: symbol)
            .font(.system(size: size * 0.4, weight: .semibold))
            .foregroundStyle(.white)
            .frame(width: size, height: size)
            .background(Circle().fill(Color.feedMe))
    }

    @ViewBuilder private func artwork(size: CGFloat) -> some View {
        Group {
            if let data = entry.artwork, let image = UIImage(data: data) {
                Image(uiImage: image).resizable().aspectRatio(contentMode: .fill)
            } else {
                ZStack {
                    Color.feedMe.opacity(0.15)
                    Image(systemName: "headphones").font(.system(size: size * 0.4)).foregroundStyle(Color.feedMe)
                }
            }
        }
        .frame(width: size, height: size)
        .clipShape(RoundedRectangle(cornerRadius: size * 0.18, style: .continuous))
        .accessibilityHidden(true)
    }
}

// MARK: Unread: how many, and the newest headlines

struct UnreadView: View {
    var entry: UnreadEntry
    var family: WidgetFamily

    var body: some View {
        content
            .widgetURL(FeedMeLink.list("unread"))
            .containerBackground(for: .widget) { Color(uiColor: .systemBackground) }
    }

    @ViewBuilder private var content: some View {
        switch family {
        case .accessoryCircular:
            ZStack {
                AccessoryWidgetBackground()
                VStack(spacing: -2) {
                    Text(countText).font(.title3.weight(.bold)).minimumScaleFactor(0.6)
                    Text("unread").font(.system(size: 9))
                }
            }
            .accessibilityElement(children: .combine)
        case .accessoryInline:
            Label("\(countText) unread", systemImage: "tray.full")
        case .accessoryRectangular:
            VStack(alignment: .leading, spacing: 1) {
                Label("\(countText) unread", systemImage: "tray.full").font(.caption2.weight(.semibold))
                Text(entry.headlines.first?.title ?? (entry.empty ? String(localized: "Open Feed Me to see your articles") : String(localized: "You're all caught up")))
                    .font(.headline).lineLimit(2).privacySensitive()
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        case .systemMedium:
            HStack(alignment: .top, spacing: 14) {
                countColumn.frame(width: 84, alignment: .leading)
                headlineList(3)
            }
        case .systemLarge, .systemExtraLarge:
            VStack(alignment: .leading, spacing: 10) {
                HStack(alignment: .firstTextBaseline) {
                    Text(countText).font(.system(size: 34, weight: .bold, design: .rounded))
                    Text("unread").font(.headline).foregroundStyle(.secondary)
                    Spacer()
                    Image(systemName: "dot.radiowaves.up.forward").foregroundStyle(Color.feedMe).accessibilityHidden(true)
                }
                headlineList(6)
            }
        default:
            VStack(alignment: .leading, spacing: 2) {
                countColumn
                Spacer(minLength: 4)
                if let h = entry.headlines.first {
                    Text(h.title).font(.caption.weight(.medium)).lineLimit(3)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        }
    }

    private var countColumn: some View {
        VStack(alignment: .leading, spacing: 0) {
            Image(systemName: "dot.radiowaves.up.forward").font(.footnote.weight(.semibold)).foregroundStyle(Color.feedMe)
                .accessibilityHidden(true)
            Text(countText)
                .font(.system(size: 38, weight: .bold, design: .rounded)).minimumScaleFactor(0.5).lineLimit(1)
            Text("Unread").font(.caption.weight(.semibold)).foregroundStyle(.secondary)
        }
        .accessibilityElement(children: .combine)
    }

    @ViewBuilder private func headlineList(_ n: Int) -> some View {
        if entry.headlines.isEmpty {
            VStack(alignment: .leading, spacing: 4) {
                Text(entry.empty ? "Open Feed Me to see your latest articles here." : "You're all caught up.")
                    .font(.subheadline).foregroundStyle(.secondary)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        } else {
            VStack(alignment: .leading, spacing: 8) {
                ForEach(entry.headlines.prefix(n)) { h in
                    Link(destination: FeedMeLink.article(h.id)) {
                        VStack(alignment: .leading, spacing: 1) {
                            Text(h.title).font(.subheadline.weight(.medium)).foregroundStyle(.primary)
                                .lineLimit(family == .systemMedium ? 1 : 2)
                            Text(verbatim: "\(h.source) · \(Self.ago(h.date))")
                                .font(.caption2).foregroundStyle(.secondary).lineLimit(1)
                                .accessibilityLabel(Text(verbatim: "\(h.source), \(Self.ago(h.date, spoken: true))"))
                        }
                        .multilineTextAlignment(.leading)
                        .frame(maxWidth: .infinity, alignment: .leading)
                    }
                    .tint(.primary)
                }
                Spacer(minLength: 0)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    /// "–" until the app has shared anything, in every size.
    private var countText: String { entry.empty ? "–" : Self.count(entry.unread) }

    static func count(_ n: Int) -> String { n > 999 ? "999+" : "\(n)" }

    /// How long ago, rounded down like the app's list ("7h" from 7 h 0 min to 7 h 59 min; the system's relative
    /// format rounds to the nearest, so the widget said "8 hr. ago" where the list said "7h").
    static func ago(_ d: Date, now: Date = .now, spoken: Bool = false) -> String {
        let s = now.timeIntervalSince(d)
        func n(_ v: Int, _ short: String, _ long: String) -> String { spoken ? "\(v) \(long)\(v == 1 ? "" : "s") ago" : "\(v)\(short) ago" }
        if s < 60 { return spoken ? "just now" : "now" }
        if s < 3600 { return n(Int(s / 60), "m", "minute") }
        if s < 86400 { return n(Int(s / 3600), "h", "hour") }
        if s < 604800 { return n(Int(s / 86400), "d", "day") }
        return d.formatted(.dateTime.month(.abbreviated).day())
    }
}

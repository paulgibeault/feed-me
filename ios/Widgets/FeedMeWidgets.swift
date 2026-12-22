import SwiftUI
import WidgetKit

/// Feed Me's widgets: what you're listening to (with play/pause), and what's unread. They read what the app shares
/// in the App Group (SharedStore); the app reloads them when that changes, so the timelines hold one entry.
@main
struct FeedMeWidgets: WidgetBundle {
    var body: some Widget {
        ListeningWidget()
        UnreadWidget()
    }
}

struct ListeningProvider: TimelineProvider {
    func placeholder(in context: Context) -> ListeningEntry { .sample }

    func getSnapshot(in context: Context, completion: @escaping (ListeningEntry) -> Void) {
        let entry = ListeningEntry.current()
        completion(context.isPreview && entry.episode == nil ? .sample : entry)
    }

    func getTimeline(in context: Context, completion: @escaping (Timeline<ListeningEntry>) -> Void) {
        // the app reloads this on every play, pause and new episode; the refresh is for a player iOS stopped. Paused,
        // a second entry turns the widget to the shows two hours later without the app.
        completion(Timeline(entries: ListeningEntry.currentTimeline(), policy: .after(.now.addingTimeInterval(30 * 60))))
    }
}

struct UnreadProvider: TimelineProvider {
    func placeholder(in context: Context) -> UnreadEntry { .sample }

    func getSnapshot(in context: Context, completion: @escaping (UnreadEntry) -> Void) {
        let entry = UnreadEntry.current()
        completion(context.isPreview && entry.empty ? .sample : entry)
    }

    func getTimeline(in context: Context, completion: @escaping (Timeline<UnreadEntry>) -> Void) {
        // the app reloads it when its lists change; the refresh keeps "2 hr ago" true
        completion(Timeline(entries: [.current()], policy: .after(.now.addingTimeInterval(30 * 60))))
    }
}

struct ListeningWidget: Widget {
    var body: some WidgetConfiguration {
        StaticConfiguration(kind: WidgetKind.listening, provider: ListeningProvider()) { entry in
            ListeningEntryView(entry: entry)
        }
        .configurationDisplayName("Listening")
        .description("The episode you're listening to, with play and pause. After a while, your shows and what's new in them.")
        .supportedFamilies([.systemSmall, .systemMedium, .accessoryRectangular, .accessoryCircular, .accessoryInline])
    }
}

struct UnreadWidget: Widget {
    var body: some WidgetConfiguration {
        StaticConfiguration(kind: WidgetKind.unread, provider: UnreadProvider()) { entry in
            UnreadEntryView(entry: entry)
        }
        .configurationDisplayName("Unread")
        .description("How many articles are waiting, and the newest headlines.")
        .supportedFamilies([.systemSmall, .systemMedium, .systemLarge, .accessoryRectangular, .accessoryCircular, .accessoryInline])
    }
}

private struct ListeningEntryView: View {
    @Environment(\.widgetFamily) private var family
    var entry: ListeningEntry
    var body: some View { ListeningView(entry: entry, family: family) }
}

private struct UnreadEntryView: View {
    @Environment(\.widgetFamily) private var family
    var entry: UnreadEntry
    var body: some View { UnreadView(entry: entry, family: family) }
}

#Preview("Listening", as: .systemSmall) {
    ListeningWidget()
} timeline: {
    ListeningEntry.sample
    ListeningEntry(date: .now, episode: ListeningEntry.sample.episode, playing: true)
    ListeningEntry.sampleShowsEntry
    ListeningEntry(date: .now)
}

#Preview("Listening, medium", as: .systemMedium) {
    ListeningWidget()
} timeline: {
    ListeningEntry.sample
    ListeningEntry.sampleShowsEntry
}

#Preview("Unread", as: .systemMedium) {
    UnreadWidget()
} timeline: {
    UnreadEntry.sample
    UnreadEntry(date: .now, empty: true)
}

#Preview("Unread, Lock Screen", as: .accessoryRectangular) {
    UnreadWidget()
} timeline: {
    UnreadEntry.sample
}

import AppIntents

// The podcast intents, declared here for both the app and the widgets (the widget's buttons name them). As
// AudioPlaybackIntents they always run in the app's process, which iOS starts in the background when needed, so
// `perform()` lives in the app (FeedMe/Shortcuts.swift); the widget extension only has stand-ins
// (Widgets/IntentStubs.swift) that never run.

struct ResumePodcastIntent: AudioPlaybackIntent {
    static let title: LocalizedStringResource = "Resume Podcast"
    static let description = IntentDescription("Continues the episode you were listening to, from where you stopped. If you finished it, plays the newest episode you haven't heard.")
}

struct PausePodcastIntent: AudioPlaybackIntent {
    static let title: LocalizedStringResource = "Pause Podcast"
    static let description = IntentDescription("Pauses the episode that's playing.")
}

struct PlayLatestEpisodeIntent: AudioPlaybackIntent {
    static let title: LocalizedStringResource = "Play Latest Episode"
    static let description = IntentDescription("Plays the newest podcast episode you haven't heard, from your subscriptions.")
}

/// Why a podcast intent couldn't do anything (Siri says it; Shortcuts shows it).
enum PodcastIntentError: Error, CustomLocalizedStringResourceConvertible {
    case nothingToResume
    case noNewEpisode

    var localizedStringResource: LocalizedStringResource {
        switch self {
        case .nothingToResume: "There's no episode to resume. Play one in Feed Me first."
        case .noNewEpisode: "There's no new episode. Open Feed Me to refresh your podcasts."
        }
    }
}

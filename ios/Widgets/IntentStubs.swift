import AppIntents

// The widget's buttons name these intents, but as AudioPlaybackIntents iOS runs them in the app (FeedMe/Shortcuts.swift
// has the real perform()). These stand-ins only complete the declarations in this extension.

extension ResumePodcastIntent {
    func perform() async throws -> some IntentResult { .result() }
}

extension PausePodcastIntent {
    func perform() async throws -> some IntentResult { .result() }
}

extension PlayLatestEpisodeIntent {
    func perform() async throws -> some IntentResult { .result() }
}

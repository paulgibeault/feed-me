import Foundation
import UIKit

/// Where a Pocket Handoff is.
enum HandoffPhase: Equatable {
    /// Nothing handed over. A paired video may be playing, with its episode pre-warmed in AudioEngine's standby slot.
    case idle
    /// The app resigned active with a paired video playing (the screen may be locking, or Control Center or a call
    /// banner came down): the video is paused and its episode plays at volume 0 (AudioEngine.warmUpHandoff).
    case prepared(seq: Int)
    /// The app is in the background: the episode plays, faded in, where the video was.
    case active(seq: Int, since: Date)

    var name: String {
        switch self {
        case .idle: return "idle"
        case .prepared: return "prepared"
        case .active: return "active"
        }
    }
}

/// Pocket Handoff: a paired YouTube video playing when the phone locks goes on as its podcast episode, from the same
/// moment, and comes back to the video when the phone is unlocked on it.
///
///     idle ──resign──▶ prepared ──background──▶ active ──foreground──▶ idle (to-video, sync-paused or kept-audio)
///                         │
///                         └─foreground, still active after 350 ms (Control Center, a banner)──▶ idle (cancelled: the
///                           player gets back what it held, the video plays on)
///
/// The page tells it about the video and its pair (`syncFromPage`, the bridge's `doctor.sync`). AppLifecycle
/// calls the three lifecycle steps and does the web-media side (pausing and suspending the page's video, delivering
/// the payloads); AudioEngine does the audio. Its log lines (`[handoff] yt->pod`, `pod->yt`, `[app] bg`/`fg`) are the
/// ones the Flight Recorder has always had, so logs from before and after compare.
@MainActor
final class PocketHandoff {
    static let shared = PocketHandoff()

    /// A deferred `app` event for the page: the video resuming after a resign that wasn't a lock.
    var onDeferredAppEvent: (([String: Any]) -> Void)?

    /// What the page last said about the video on screen and its paired episode.
    struct Pair {
        var ytArticleId: String?
        var ytVideoId: String?
        var ytTime: Double = 0
        var ytDuration: Double = 0
        var ytPlaying = false
        var ytUpdatedAt = Date.distantPast
        /// The audio went back to the video, which the page is starting (it doesn't report playing yet).
        var ytResumingSince: Date?
        var audioId: String?
        var audioUrl: String?
        var title = ""
        var show = ""
        var art: String?
        var rate: Float = 1
        var syncOffset: Double = 0 // audioTime = videoTime + syncOffset
        var enabled = true
        var autoResumeVideo = true
        var readerOnPaired = false

        var ytResuming: Bool { ytResumingSince.map { Date().timeIntervalSince($0) < 15 } ?? false }
        /// The video plays, or is about to.
        var ytWanted: Bool { ytPlaying || ytResuming }
        var audioURL: URL? { audioUrl.flatMap(URL.init(string:)).flatMap { $0.isWebURL ? $0 : nil } }
    }

    private(set) var phase: HandoffPhase = .idle
    private(set) var pair = Pair()
    var isActive: Bool { if case .active = phase { return true } else { return false } }
    var isPrepared: Bool { if case .prepared = phase { return true } else { return false } }

    private var seq = 0
    private var debounce: DispatchWorkItem?
    private var bgTask: UIBackgroundTaskIdentifier = .invalid
    private var bgTaskWork: DispatchWorkItem?
    private var lastIgnoredBgKey: String?
    private var lastIgnoredBgAt = Date.distantPast
    /// How long the background task holds the app awake until the episode renders audio (iOS allows about 30 s).
    private static let bgTaskLimit: TimeInterval = 25

    private init() {}

    private func record(_ tag: String, _ detail: String) { StreamDoctor.shared.record(tag, detail) }
    private var audio: AudioEngine { AudioEngine.shared }

    // MARK: the page

    func syncFromPage(_ args: [String: Any]) {
        func str(_ k: String) -> String? {
            guard let s = args[k] as? String, !s.isEmpty else { return nil }
            return s
        }
        // finite and within reason: these times end up in Int(_:), which traps on NaN, ∞ and numbers too large for an Int
        func num(_ k: String) -> Double? { ((args[k] as? NSNumber)?.doubleValue).flatMap { $0.isFinite && abs($0) < 1e9 ? $0 : nil } }

        let wasYtPlaying = pair.ytPlaying
        pair.ytArticleId = str("ytArticleId")
        pair.ytVideoId = str("ytVideoId")
        if let t = num("ytTime"), t >= 0 { pair.ytTime = t }
        if let d = num("ytDur"), d >= 0 { pair.ytDuration = d }
        let ytPlaying = args["ytPlaying"] as? Bool ?? false
        pair.ytPlaying = ytPlaying
        pair.ytUpdatedAt = Date()
        let pairedId = str("pairedAudioId")
        pair.audioId = pairedId
        pair.audioUrl = str("pairedAudioUrl")
        pair.title = str("pairedTitle") ?? ""
        pair.show = str("pairedShow") ?? ""
        pair.art = str("pairedArt")
        if let r = num("rate"), r > 0 { pair.rate = Float(r) }
        if let off = num("syncOffset") { pair.syncOffset = off }
        if let he = args["handoffEnabled"] as? Bool { pair.enabled = he }
        if let ar = args["autoResumeVideo"] as? Bool { pair.autoResumeVideo = ar }
        if let on = args["readerOnPaired"] as? Bool { pair.readerOnPaired = on }

        if ytPlaying {
            // Never let a late/rogue YouTube state=1 message while backgrounded, resigning, or in Pocket Handoff kill the podcast!
            if phase != .idle || UIApplication.shared.applicationState == .background {
                pair.ytPlaying = false
                let key = "\(pair.ytVideoId ?? "-")|\(phase.name)"
                let now = Date()
                if key != lastIgnoredBgKey || now.timeIntervalSince(lastIgnoredBgAt) >= 15.0 {
                    lastIgnoredBgKey = key
                    lastIgnoredBgAt = now
                    record("yt", "ignored-bg-playing v=\(pair.ytVideoId ?? "-") t=\(Int(pair.ytTime))s handoff=\(phase.name)")
                }
                return
            }
            lastIgnoredBgKey = nil
            pair.ytResumingSince = nil // it plays now
            if !wasYtPlaying {
                record("yt", "playing v=\(pair.ytVideoId ?? "-") t=\(Int(pair.ytTime))s paired=\(pairedId != nil)")
            }
        } else if wasYtPlaying {
            if phase == .idle {
                pair.ytResumingSince = nil
                record("yt", "paused v=\(pair.ytVideoId ?? "-") t=\(Int(pair.ytTime))s")
            } else if isPrepared {
                // our own resign-prep paused it; the handoff stays armed for the background that follows
                record("yt", "paused-prep v=\(pair.ytVideoId ?? "-") t=\(Int(pair.ytTime))s")
            }
        } else if pair.ytVideoId == nil {
            pair.ytResumingSince = nil // the video was closed before it started again
        }
        // Pre-warm the paired podcast into standby as soon as a paired video is open (unless another native podcast
        // is actively playing or we are offline), so locking soon after Play finds the asset metadata already warmed.
        let otherNativePlaying = audio.intent == .playing && !ytPlaying
        let online = NetState.shared.state["online"] == true
        if pair.enabled, phase == .idle, !otherNativePlaying, online, ytPlaying || pair.readerOnPaired,
           let pid = pairedId, let u = pair.audioURL {
            audio.prewarmStandby(url: u, key: pid, at: max(0, pair.ytTime + pair.syncOffset), rate: pair.rate,
                                 title: pair.title, artist: pair.show, art: pair.art)
        } else if !ytPlaying && !pair.readerOnPaired && phase == .idle {
            audio.clearStandby()
        }
    }

    /// YouTube's time now: the page's last word, plus the time since (its syncs come about once a second, less often
    /// as the app resigns).
    private var liveYtTime: Double {
        guard pair.ytPlaying else { return pair.ytTime }
        let elapsed = Date().timeIntervalSince(pair.ytUpdatedAt)
        guard elapsed > 0, elapsed < 3.0 else { return pair.ytTime }
        return pair.ytTime + elapsed
    }

    /// The paired episode, when a handoff can happen now.
    private var handoffTarget: (id: String, url: URL)? {
        guard pair.enabled, let id = pair.audioId, let u = pair.audioURL else { return nil }
        return (id, u)
    }

    // MARK: the lifecycle (AppLifecycle calls these)

    /// `willResignActive`, while the app is still foreground-eligible: with a paired video playing, pause the video
    /// (`beforePrepare`) and start its episode silently, claiming the audio session from WebKit's GPU process before
    /// the background makes that fail. Returns the page's `app` payload, or nil when there's nothing to prepare.
    func handleAppWillResignActive(webInFullscreenOrPiP: Bool, beforePrepare: (() -> Void)? = nil) -> [String: Any]? {
        cancelDebounce()
        guard !webInFullscreenOrPiP, phase == .idle, pair.ytWanted, let target = handoffTarget else { return nil }
        beforePrepare?()
        seq += 1
        let s = seq
        phase = .prepared(seq: s)
        let ytNow = liveYtTime
        let audioT = max(0, ytNow + pair.syncOffset - 0.75)
        audio.warmUpHandoff(url: target.url, key: target.id, at: audioT, rate: pair.rate, title: pair.title, artist: pair.show, art: pair.art)
        record("handoff", "resign-prep seq=\(s) key=\(StreamDoctor.short(target.id)) ytT=\(Int(ytNow))s audioT=\(Int(audioT))s \(audio.debugSummary)")
        return ["state": "resign", "seq": s, "handoff": "prepare"]
    }

    /// Called by AudioEngine when the queue advances while Pocket Handoff owns background playback.
    func didAdvanceInPocket(to item: AudioEngine.QueuedItem) {
        guard isActive else { return }
        if let ytArt = item.ytArticleId, !ytArt.isEmpty, let ytVid = item.ytVideoId, !ytVid.isEmpty {
            pair.ytArticleId = ytArt
            pair.ytVideoId = ytVid
            pair.audioId = item.id
            pair.audioUrl = item.url.absoluteString
            pair.title = item.title
            pair.show = item.show
            pair.art = item.art
            pair.rate = item.rate > 0 ? item.rate : 1
            pair.syncOffset = item.syncOffset
            pair.ytTime = item.at
            record("handoff", "advance-paired key=\(StreamDoctor.short(item.id))")
        } else {
            phase = .idle
            audio.finishHandoff()
            record("handoff", "advance-audio-only key=\(StreamDoctor.short(item.id))")
        }
    }

    /// `didEnterBackground`: a prepared handoff (or a paired video still playing) goes on as its episode, faded in
    /// where the video was. Otherwise any warm-up is cancelled.
    func handleAppBackground(webInFullscreenOrPiP: Bool) -> [String: Any] {
        cancelDebounce()
        seq += 1
        let s = seq
        let prepared = isPrepared
        record("app", "bg seq=\(s) pip=\(webInFullscreenOrPiP) prep=\(prepared) ytPlaying=\(pair.ytPlaying) handoff=\(pair.enabled) paired=\(pair.audioId != nil)")
        guard !webInFullscreenOrPiP, prepared || pair.ytWanted, let target = handoffTarget else {
            if prepared { audio.cancelHandoff() }
            phase = .idle
            return ["state": "background", "seq": s, "pip": webInFullscreenOrPiP]
        }
        // Holds the app awake until the episode renders audio (it usually does already, from the warm-up)
        beginBgTask(seq: s)
        let ytNow = liveYtTime
        let audioT = max(0, ytNow + pair.syncOffset - 0.75)
        let started = Date()
        phase = .active(seq: s, since: started)
        pair.ytPlaying = false
        pair.ytResumingSince = nil
        audio.startHandoff(url: target.url, key: target.id, at: audioT, rate: pair.rate, title: pair.title, artist: pair.show, art: pair.art,
                           fadeIn: 0.28) { [weak self] in
            guard let self else { return }
            self.record("handoff", "rendering seq=\(s) +\(Int(Date().timeIntervalSince(started) * 1000))ms")
            self.endBgTask()
        }
        record("handoff", "yt->pod seq=\(s) key=\(StreamDoctor.short(target.id)) ytT=\(Int(ytNow))s audioT=\(Int(audioT))s off=\(Int(pair.syncOffset))s warm=\(prepared) \(audio.debugSummary)")
        return ["state": "background", "seq": s, "pip": false, "handoff": "to-audio", "audioId": target.id, "audioT": audioT, "ytT": ytNow]
    }

    /// `didBecomeActive`: back from the lock screen. An active handoff goes back to the video (if it's on screen and
    /// the episode still plays), or stays as audio; a prepared one is cancelled after 350 ms if the app is still active.
    func handleAppForeground(canResumeWeb: Bool) -> [String: Any] {
        cancelDebounce()
        seq += 1
        let s = seq
        endBgTask()
        lastIgnoredBgKey = nil
        record("app", "fg seq=\(s) handoffActive=\(isActive) prepOnly=\(isPrepared) intent=\(audio.intent.rawValue) nativePaused=\(audio.isPaused) webReady=\(canResumeWeb)")
        if isPrepared {
            // Debounced by 350 ms, staying prepared meanwhile: on iPhones with Side-Button Apple Pay, pressing Lock
            // briefly blinks willResignActive → didBecomeActive (~25–30 ms) → didEnterBackground (often without a
            // second willResignActive). Staying prepared means didEnterBackground still hands off.
            let resume = canResumeWeb && pair.autoResumeVideo && pair.readerOnPaired
            let p = pair
            let work = DispatchWorkItem { [weak self] in
                guard let self else { return }
                self.debounce = nil
                guard UIApplication.shared.applicationState == .active, self.isPrepared else { return }
                self.phase = .idle
                self.audio.cancelHandoff()
                self.audio.setWebVideoActive(true)
                if resume { self.pair.ytResumingSince = Date() }
                self.seq += 1
                let d = self.seq
                self.record("handoff", "prep-cancel-resume seq=\(d) ytT=\(Int(p.ytTime))s")
                self.onDeferredAppEvent?([
                    "state": "foreground", "seq": d, "handoff": "to-video", "resume": resume,
                    "ytArticleId": p.ytArticleId ?? "", "videoId": p.ytVideoId ?? "", "audioId": p.audioId ?? "",
                    "videoT": p.ytTime, "audioT": p.ytTime + p.syncOffset,
                ])
            }
            debounce = work
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.35, execute: work)
            var prepPayload: [String: Any] = ["state": "foreground", "seq": s, "prepPending": true]
            if !audio.finishedKeys.isEmpty { prepPayload["finishedAudioIds"] = audio.finishedKeys }
            return prepPayload
        }
        guard isActive else {
            phase = .idle
            var payload: [String: Any] = ["state": "foreground", "seq": s]
            if !audio.finishedKeys.isEmpty { payload["finishedAudioIds"] = audio.finishedKeys }
            return payload
        }
        phase = .idle
        let audioPos = audio.currentPosition
        let wasPlaying = !audio.isPaused && audio.intent == .playing && !audio.isInterrupted
        let rewind = wasPlaying ? 0.5 : 0.0
        let videoT = max(0, audioPos - pair.syncOffset - rewind)
        var payload: [String: Any] = [
            "state": "foreground", "seq": s, "resume": false,
            "ytArticleId": pair.ytArticleId ?? "", "videoId": pair.ytVideoId ?? "", "audioId": pair.audioId ?? "",
            "videoT": videoT, "audioT": audioPos,
            "finishedAudioIds": audio.finishedKeys,
        ]
        if wasPlaying && canResumeWeb && pair.autoResumeVideo && pair.readerOnPaired {
            pair.ytResumingSince = Date()
            pair.ytTime = videoT
            audio.endHandoffToVideo(fadeOut: 0.22)
            record("handoff", "pod->yt seq=\(s) resume audioT=\(Int(audioPos))s ytT=\(Int(videoT))s")
            payload["handoff"] = "to-video"
            payload["resume"] = true
        } else if !wasPlaying {
            // Paused from AirPods or the Lock Screen while locked (or interrupted without resume): stay quiet, sync both.
            pair.ytTime = videoT
            audio.finishHandoff()
            record("handoff", "pod->yt seq=\(s) sync-paused audioT=\(Int(audioPos))s ytT=\(Int(videoT))s")
            payload["handoff"] = "sync-paused"
        } else {
            // Still playing, and back to another screen (or the page reloaded, or autoResumeVideo is off): keep the audio.
            audio.finishHandoff()
            record("handoff", "kept-audio seq=\(s) audioT=\(Int(audioPos))s readerOnPaired=\(pair.readerOnPaired) webReady=\(canResumeWeb)")
            payload["handoff"] = "kept-audio"
        }
        return payload
    }

    /// Settings → Reset everything.
    func reset() {
        cancelDebounce()
        endBgTask()
        if phase != .idle { audio.cancelHandoff() }
        phase = .idle
        pair = Pair()
        lastIgnoredBgKey = nil
    }

    /// For the page's Stream Doctor dialog.
    var snapshot: [String: Any] {
        [
            "handoff": phase.name,
            "handoffActive": isActive,
            "handoffEnabled": pair.enabled,
            "ytVideoId": pair.ytVideoId ?? "",
            "ytTime": Int(pair.ytTime),
            "ytPlaying": pair.ytPlaying,
            "pairedAudioId": pair.audioId ?? "",
            "syncOffset": Int(pair.syncOffset),
        ]
    }

    // MARK: helpers

    private func cancelDebounce() {
        debounce?.cancel()
        debounce = nil
    }

    private func beginBgTask(seq s: Int) {
        endBgTask()
        var taskId: UIBackgroundTaskIdentifier = .invalid
        taskId = UIApplication.shared.beginBackgroundTask(withName: "FeedMePocketHandoff") { [weak self] in
            // UIKit invokes expiration handlers on the main thread and requires synchronous endBackgroundTask before return.
            MainActor.assumeIsolated {
                if let self, self.bgTask == taskId {
                    self.record("handoff", "bg-task expired seq=\(s) \(AudioEngine.shared.debugSummary)")
                    self.endBgTask()
                } else if taskId != .invalid {
                    UIApplication.shared.endBackgroundTask(taskId)
                }
            }
        }
        bgTask = taskId
        let w = DispatchWorkItem { [weak self] in
            guard let self, self.bgTask != .invalid else { return }
            self.record("handoff", "bg-task limit seq=\(s) (no audio rendered in \(Int(Self.bgTaskLimit))s) \(AudioEngine.shared.debugSummary)")
            self.endBgTask()
        }
        bgTaskWork = w
        DispatchQueue.main.asyncAfter(deadline: .now() + Self.bgTaskLimit, execute: w)
    }

    private func endBgTask() {
        bgTaskWork?.cancel()
        bgTaskWork = nil
        if bgTask != .invalid {
            let id = bgTask
            bgTask = .invalid
            UIApplication.shared.endBackgroundTask(id)
        }
    }

    #if DEBUG
    /// SelfTest: a paired video "playing" without a page or YouTube (the simulator has no internet in the self-test).
    func selfTestPair(audioId: String, audioUrl: String, ytTime: Double, playing: Bool) {
        syncFromPage(["ytArticleId": "st-vid", "ytVideoId": "selftestvid", "ytPlaying": playing, "ytTime": ytTime, "ytDur": 600,
                      "pairedAudioId": audioId, "pairedAudioUrl": audioUrl, "pairedTitle": "Self-test pair", "pairedShow": "Self-test",
                      "rate": 1, "syncOffset": 0, "handoffEnabled": true, "autoResumeVideo": true, "readerOnPaired": true])
    }
    var hasBgTask: Bool { bgTask != .invalid }
    #endif
}

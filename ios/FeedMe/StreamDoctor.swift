import AVFoundation
import UIKit

/// Local-first playback health monitor, Pocket Handoff coordinator, and on-device Flight Recorder.
///
/// Composed of five small tools sharing one continuously refreshed local checkpoint:
/// 1. Local Playback Checkpoint: tracks user intent separately from actual player state across WebKit reloads.
/// 2. Session & Route Guardian: handles AVAudioSession interruptions, AirPods route changes, and media-server resets.
/// 3. Stall & Network-Handoff Watchdog: recovers stalled AVPlayer streams (e.g. Wi-Fi → 5G) with bounded backoff.
/// 4. Pocket Handoff Engine: synchronously hands off a paired YouTube video to its matching podcast on lock/background
///    and fast-resumes YouTube on return when the screen is available again.
/// 5. Flight Recorder: a local-only ring buffer of timestamped media events for diagnosing real-device AirPods runs.
/// Who has the audio: the native player, the YouTube video in the page, or nothing. For the log and the page's
/// Stream Doctor dialog; the names are the ones the log has always used.
enum AudioOwner: String {
    case none, native, yt
}

@MainActor
final class StreamDoctor: NSObject {
    static let shared = StreamDoctor()

    /// Emits lightweight status updates (`recover`, `handoff`, `route`, `net`) to the page when active.
    var onEvent: (([String: Any]) -> Void)?
    /// Emits a deferred `app` event (e.g. resuming YouTube after confirming a `willResignActive` blip wasn't a lock).
    var onDeferredAppEvent: (([String: Any]) -> Void)?

    struct Checkpoint: Codable {
        var ytArticleId: String?
        var ytVideoId: String?
        var ytTime: Double = 0
        var ytDuration: Double = 0
        var ytPlaying: Bool = false
        /// Pocket Handoff gave the audio back to the video, which the page is starting (not playing yet).
        var ytResuming: Bool = false
        var ytUpdatedAt: Double = 0
        var pairedAudioId: String?
        var pairedAudioUrl: String?
        var pairedTitle: String = ""
        var pairedShow: String = ""
        var pairedArt: String?
        var pairedRate: Float = 1.0
        var syncOffset: Double = 0           // audioTime = videoTime + syncOffset
        var handoffEnabled: Bool = true
        var autoResumeVideo: Bool = true
        var readerOnPaired: Bool = false
        var handoffActive: Bool = false
        var handoffAudioStart: Double = 0
        var handoffStartedAt: Double = 0
        var recoveryCount: Int = 0
        var lastNetKind: String = "unknown"
        var lastRoute: String = ""
    }

    struct FlightEvent: Codable {
        let ts: Double                       // epoch ms
        let tag: String
        let detail: String
    }

    private(set) var checkpoint: Checkpoint
    private var log: [FlightEvent]
    private var lastProgressAt = Date.distantPast
    private var lastProgressTime: Double = -1
    private var playingAnchorTime: Double = -1
    private var stallSince: Date?
    private var stallAttempts = 0
    private var nextRetryAt = Date.distantPast
    private var watchdogTimer: Timer?
    private var interrupted = false
    /// An interruption (call, Siri) owns the pause: AudioEngine's AVKit-pause check leaves those to this class.
    var isInterrupted: Bool { interrupted }
    /// When the audio route last changed; iOS pauses the player for some route changes, which aren't the listener's.
    private(set) var lastRouteChangeAt = Date.distantPast
    private(set) var handoffPrepared = false
    private var prepResumeWork: DispatchWorkItem?
    private var handoffInterruptRecovered = false
    private var handoffSeq = 0
    private var bgTask: UIBackgroundTaskIdentifier = .invalid
    private var bgTaskWork: DispatchWorkItem?
    private var lastPersist = Date.distantPast
    private var lastIgnoredBgKey: String?
    private var lastIgnoredBgAt = Date.distantPast
    private var sessionObservers: [NSObjectProtocol] = []

    private static let checkpointKey = "feedme.doctor.checkpoint"
    private static let logKey = "feedme.doctor.log"
    private static let maxLog = 120
    private static let persistLogCount = 40
    private static let maxStallAttempts = 3

    private override init() {
        if let d = UserDefaults.standard.data(forKey: Self.checkpointKey),
           let c = try? JSONDecoder().decode(Checkpoint.self, from: d) {
            var loaded = c
            // Never carry active playback or in-flight handoff state across a fresh app launch.
            loaded.ytResuming = false
            loaded.handoffActive = false
            loaded.ytPlaying = false
            checkpoint = loaded
        } else {
            checkpoint = Checkpoint()
        }
        if let d = UserDefaults.standard.data(forKey: Self.logKey),
           let evs = try? JSONDecoder().decode([FlightEvent].self, from: d) {
            log = Array(evs.suffix(Self.maxLog))
        } else {
            log = []
        }
        super.init()

        checkpoint.lastNetKind = NetState.shared.interfaceKind
        checkpoint.lastRoute = currentRouteSummary()

        // Always deliver AVAudioSession notifications on the main queue so @MainActor state is never touched off-main.
        let nc = NotificationCenter.default
        sessionObservers = [
            nc.addObserver(forName: AVAudioSession.interruptionNotification, object: nil, queue: .main) { [weak self] n in
                MainActor.assumeIsolated { self?.onInterruption(n) }
            },
            nc.addObserver(forName: AVAudioSession.routeChangeNotification, object: nil, queue: .main) { [weak self] n in
                MainActor.assumeIsolated { self?.onRouteChange(n) }
            },
            nc.addObserver(forName: AVAudioSession.mediaServicesWereResetNotification, object: nil, queue: .main) { [weak self] n in
                MainActor.assumeIsolated { self?.onMediaServicesReset(n) }
            },
        ]

        NetState.shared.onChange = { [weak self] state, kind in
            Task { @MainActor in self?.onNetworkChanged(online: state["online"] ?? false, kind: kind) }
        }
        record("boot", "net=\(checkpoint.lastNetKind) route=\(checkpoint.lastRoute)")
    }

    /// The native player plays, or should (stalled, buffering, starting).
    private var nativePlaying: Bool { AudioEngine.shared.intent == .playing }

    /// Who has the audio now.
    var owner: AudioOwner {
        let a = AudioEngine.shared
        if a.intent == .playing { return .native }
        if checkpoint.ytPlaying || checkpoint.ytResuming { return .yt }
        return a.currentKey != nil && !a.isYieldedToWeb ? .native : .none
    }

    /// The owner's intent.
    var ownerIntent: PlayerIntent {
        switch owner {
        case .native: return AudioEngine.shared.intent
        case .yt: return .playing
        case .none: return .paused
        }
    }

    // MARK: Flight Recorder

    func record(_ tag: String, _ detail: String) {
        let now = Date().timeIntervalSince1970 * 1000
        log.append(FlightEvent(ts: now, tag: tag, detail: detail))
        if log.count > Self.maxLog { log.removeFirst(log.count - Self.maxLog) }
        persist(force: tag == "handoff" || tag == "recover" || tag == "interrupt" || tag == "route")
    }

    func clearLog() {
        log.removeAll()
        UserDefaults.standard.removeObject(forKey: Self.logKey)
        record("log", "cleared")
    }

    /// Full local reset (called from Settings → "Reset everything"): clears persisted checkpoint and flight log.
    func resetAll() {
        stopWatchdog()
        endBgTask()
        AudioEngine.shared.stopSilenceBridge()
        prepResumeWork?.cancel()
        prepResumeWork = nil
        interrupted = false
        handoffPrepared = false
        handoffInterruptRecovered = false
        lastIgnoredBgKey = nil
        lastIgnoredBgAt = .distantPast
        checkpoint = Checkpoint()
        checkpoint.lastNetKind = NetState.shared.interfaceKind
        checkpoint.lastRoute = currentRouteSummary()
        log.removeAll()
        UserDefaults.standard.removeObject(forKey: Self.checkpointKey)
        UserDefaults.standard.removeObject(forKey: Self.logKey)
    }

    func snapshot() -> [String: Any] {
        let fmt = DateFormatter()
        fmt.dateFormat = "HH:mm:ss.SSS"
        let events: [[String: Any]] = log.suffix(Self.maxLog).reversed().map { ev in
            ["ts": ev.ts, "time": fmt.string(from: Date(timeIntervalSince1970: ev.ts / 1000)), "tag": ev.tag, "detail": ev.detail]
        }
        let cp: [String: Any] = [
            "engine": owner.rawValue,
            "intent": ownerIntent.rawValue,
            "ytVideoId": checkpoint.ytVideoId ?? "",
            "ytTime": Int(checkpoint.ytTime),
            "ytPlaying": checkpoint.ytPlaying,
            "pairedAudioId": checkpoint.pairedAudioId ?? "",
            "syncOffset": Int(checkpoint.syncOffset),
            "handoffEnabled": checkpoint.handoffEnabled,
            "handoffActive": checkpoint.handoffActive,
            "recoveries": checkpoint.recoveryCount,
            "net": NetState.shared.interfaceKind,
            "route": currentRouteSummary(),
            "nativeKey": AudioEngine.shared.currentKey ?? "",
            "nativePaused": AudioEngine.shared.isPaused,
            "nativeTime": Int(AudioEngine.shared.currentPosition),
        ]
        return ["checkpoint": cp, "events": events]
    }

    // MARK: Page checkpoint sync

    func syncFromPage(_ args: [String: Any]) {
        func str(_ k: String) -> String? {
            guard let s = args[k] as? String, !s.isEmpty else { return nil }
            return s
        }
        // finite and within reason: these times end up in Int(_:), which traps on NaN, ∞ and numbers too large for an Int
        func num(_ k: String) -> Double? { ((args[k] as? NSNumber)?.doubleValue).flatMap { $0.isFinite && abs($0) < 1e9 ? $0 : nil } }

        let wasYtPlaying = checkpoint.ytPlaying
        checkpoint.ytArticleId = str("ytArticleId")
        checkpoint.ytVideoId = str("ytVideoId")
        if let t = num("ytTime"), t.isFinite, t >= 0 { checkpoint.ytTime = t }
        if let d = num("ytDur"), d.isFinite, d >= 0 { checkpoint.ytDuration = d }
        let ytPlaying = args["ytPlaying"] as? Bool ?? false
        checkpoint.ytPlaying = ytPlaying
        checkpoint.ytUpdatedAt = Date().timeIntervalSince1970

        let pairedId = str("pairedAudioId")
        let pairedUrl = str("pairedAudioUrl")
        checkpoint.pairedAudioId = pairedId
        checkpoint.pairedAudioUrl = pairedUrl
        checkpoint.pairedTitle = str("pairedTitle") ?? ""
        checkpoint.pairedShow = str("pairedShow") ?? ""
        checkpoint.pairedArt = str("pairedArt")
        if let r = num("rate"), r.isFinite, r > 0 { checkpoint.pairedRate = Float(r) }
        if let off = num("syncOffset"), off.isFinite { checkpoint.syncOffset = off }
        if let he = args["handoffEnabled"] as? Bool { checkpoint.handoffEnabled = he }
        if let ar = args["autoResumeVideo"] as? Bool { checkpoint.autoResumeVideo = ar }
        if let on = args["readerOnPaired"] as? Bool { checkpoint.readerOnPaired = on }

        if ytPlaying {
            // Never let a late/rogue YouTube state=1 message while backgrounded, resigning, or in Pocket Handoff kill the podcast!
            if checkpoint.handoffActive || handoffPrepared || UIApplication.shared.applicationState == .background {
                checkpoint.ytPlaying = false
                let key = "\(checkpoint.ytVideoId ?? "-")|\(checkpoint.handoffActive)|\(handoffPrepared)"
                let now = Date()
                if key != lastIgnoredBgKey || now.timeIntervalSince(lastIgnoredBgAt) >= 15.0 {
                    lastIgnoredBgKey = key
                    lastIgnoredBgAt = now
                    record("yt", "ignored-bg-playing v=\(checkpoint.ytVideoId ?? "-") t=\(Int(checkpoint.ytTime))s handoffActive=\(checkpoint.handoffActive) prep=\(handoffPrepared)")
                }
                return
            }
            lastIgnoredBgKey = nil
            checkpoint.ytResuming = false // it plays now
            checkpoint.handoffActive = false
            stopWatchdog()
            if !wasYtPlaying {
                record("yt", "playing v=\(checkpoint.ytVideoId ?? "-") t=\(Int(checkpoint.ytTime))s paired=\(pairedId != nil)")
            }
        } else {
            if wasYtPlaying && !checkpoint.handoffActive && !handoffPrepared {
                checkpoint.ytResuming = false
                record("yt", "paused v=\(checkpoint.ytVideoId ?? "-") t=\(Int(checkpoint.ytTime))s")
            } else if wasYtPlaying && handoffPrepared {
                // Our own resign-prep paused YouTube; keep intent="playing" armed so a Side-Button lock blink
                // cannot abort Pocket Handoff when didEnterBackground arrives ~30 ms later.
                record("yt", "paused-prep v=\(checkpoint.ytVideoId ?? "-") t=\(Int(checkpoint.ytTime))s")
            } else if checkpoint.ytVideoId == nil && checkpoint.ytResuming && !handoffPrepared {
                checkpoint.ytResuming = false // the video was closed before it started again
                AudioEngine.shared.clearStandby()
            }
        }
        // Pre-warm the paired podcast into standby as soon as a paired video is open (unless another native podcast
        // is actively playing or we are offline), so locking soon after Play finds the asset metadata already warmed.
        let otherNativePlaying = nativePlaying && !ytPlaying
        let online = NetState.shared.state["online"] == true
        if checkpoint.handoffEnabled, !checkpoint.handoffActive, !handoffPrepared, !otherNativePlaying, online,
           (ytPlaying || checkpoint.readerOnPaired),
           let pid = pairedId, let uStr = pairedUrl, let u = URL(string: uStr), u.isWebURL {
            let target = max(0, checkpoint.ytTime + checkpoint.syncOffset)
            AudioEngine.shared.prewarmStandby(
                url: u, key: pid, at: target, rate: checkpoint.pairedRate,
                title: checkpoint.pairedTitle, artist: checkpoint.pairedShow, art: checkpoint.pairedArt
            )
        } else if !ytPlaying && !checkpoint.readerOnPaired && !handoffPrepared && !checkpoint.handoffActive {
            AudioEngine.shared.clearStandby()
        }
        persist(force: ytPlaying != wasYtPlaying)
    }

    // MARK: Native AudioEngine hooks

    /// The native player was started: by AudioEngine.play(), or by AVKit's or Picture in Picture's play button
    /// (`external`). Its intent is playing (AudioEngine.intent).
    func nativeWillPlay(key: String?, external: Bool = false) {
        prepResumeWork?.cancel()
        prepResumeWork = nil
        handoffPrepared = false
        interrupted = false
        checkpoint.ytResuming = false
        resetWatchdogState(at: AudioEngine.shared.currentPosition)
        startWatchdog()
        record("native", "\(external ? "play-ext" : "play") key=\(short(key)) t=\(Int(lastProgressTime))s")
        persist(force: true)
    }

    /// The native player was paused (its intent is paused now): by the listener (`userInitiated`; `external` when it
    /// was AVKit's or Picture in Picture's button), or by the app itself (yielding to a video, a fade, a stale wake).
    func nativePaused(userInitiated: Bool, key: String?, external: Bool = false) {
        stopWatchdog()
        if userInitiated {
            persist(force: true)
            record("native", "\(external ? "pause-ext" : "pause-user") key=\(short(key)) engine=\(owner.rawValue) t=\(Int(AudioEngine.shared.currentPosition))s")
        } else {
            record("native", "pause-sys key=\(short(key)) t=\(Int(AudioEngine.shared.currentPosition))s")
        }
    }

    func nativeUnloaded() {
        prepResumeWork?.cancel()
        prepResumeWork = nil
        handoffPrepared = false
        checkpoint.handoffActive = false
        interrupted = false
        stopWatchdog()
        endBgTask()
        record("native", "unload")
        persist(force: true)
    }

    func nativeEnded() {
        prepResumeWork?.cancel()
        prepResumeWork = nil
        handoffPrepared = false
        checkpoint.handoffActive = false
        interrupted = false
        stopWatchdog()
        endBgTask()
        record("native", "ended")
        persist(force: true)
    }

    func nativeProgress(time: Double, waitingReason: AVPlayer.WaitingReason?, isActuallyPlaying: Bool) {
        guard nativePlaying, !interrupted else { return }
        let now = Date()
        guard isActuallyPlaying, waitingReason == nil else {
            // Still buffering/waiting (e.g. during a handoff seek): never stop silenceBridge or clear stalls yet!
            if waitingReason != nil, stallSince == nil {
                stallSince = now
                record("stall", "waiting reason=\(waitingReason?.rawValue ?? "?") t=\(Int(time))s")
            }
            return
        }
        // Establish a `.playing` anchor first so an initial seek jump (0s -> 119s while buffering) never counts as rendered progress.
        if playingAnchorTime < 0 || time < playingAnchorTime - 0.5 {
            playingAnchorTime = time
            lastProgressTime = time
            return
        }
        if time - playingAnchorTime >= 0.35 {
            playingAnchorTime = time
            lastProgressTime = time
            lastProgressAt = now
            stallSince = nil
            if stallAttempts > 0 {
                record("recover", "resumed at \(Int(time))s after \(stallAttempts) attempt(s)")
                stallAttempts = 0
            }
            AudioEngine.shared.stopSilenceBridge()
            endBgTask()
        }
    }

    func nativeStalled() {
        guard nativePlaying, !interrupted else { return }
        if stallSince == nil { stallSince = Date() }
        record("stall", "playbackStalled t=\(Int(AudioEngine.shared.currentPosition))s net=\(NetState.shared.interfaceKind)")
        attemptNativeRecovery(trigger: "playbackStalled", forceRebuild: false)
    }

    func nativeItemFailed(_ message: String) {
        record("error", "itemFailed: \(message)")
        guard nativePlaying, !interrupted else { return }
        // A failed AVPlayerItem is permanently unusable: rebuild immediately instead of wasting attempt 1 on a nudge.
        attemptNativeRecovery(trigger: "itemFailed", forceRebuild: true)
    }

    // MARK: Pocket Handoff (resign / background / foreground)

    /// Estimates live YouTube time at the moment of resign/lock to avoid up to ~1 s of staleness from throttled JS syncs.
    private var liveYtTime: Double {
        guard checkpoint.ytPlaying, checkpoint.ytUpdatedAt > 0 else { return checkpoint.ytTime }
        let elapsed = Date().timeIntervalSince1970 - checkpoint.ytUpdatedAt
        guard elapsed > 0, elapsed < 3.0 else { return checkpoint.ytTime }
        return checkpoint.ytTime + elapsed
    }

    /// Called synchronously from `UIApplication.willResignActiveNotification` while the app is STILL foreground-eligible
    /// to reclaim `AVAudioSession` from `WebKit.GPU` (iOS rejects `setActive(true)` once `didEnterBackground` has started
    /// if another process like `WebKit.GPU` held audio). Runs `beforePrepare` (suspending WebKit media) first, then starts
    /// a silent zero-PCM audio bridge so CoreAudio / A2DP stays active across lock while remaining inaudible.
    func handleAppWillResignActive(webInFullscreenOrPiP: Bool, beforePrepare: (() -> Void)? = nil) -> [String: Any]? {
        prepResumeWork?.cancel()
        prepResumeWork = nil
        guard !webInFullscreenOrPiP, !checkpoint.handoffActive, !handoffPrepared else { return nil }
        let ytActiveOrResuming = checkpoint.ytPlaying || checkpoint.ytResuming
        guard checkpoint.handoffEnabled,
              ytActiveOrResuming,
              let pid = checkpoint.pairedAudioId,
              let uStr = checkpoint.pairedAudioUrl,
              let url = URL(string: uStr), url.isWebURL else {
            return nil
        }
        beforePrepare?()
        handoffSeq += 1
        let seq = handoffSeq
        handoffPrepared = true
        let ytNow = liveYtTime
        let targetAudioT = max(0, ytNow + checkpoint.syncOffset - 0.75)
        // Promote the paired podcast item & claim `.playback` AVAudioSession right now while foreground-eligible.
        AudioEngine.shared.prepareHandoff(
            url: url,
            key: pid,
            at: targetAudioT,
            rate: checkpoint.pairedRate,
            title: checkpoint.pairedTitle,
            artist: checkpoint.pairedShow,
            art: checkpoint.pairedArt
        )
        record("handoff", "resign-prep seq=\(seq) key=\(short(pid)) ytT=\(Int(ytNow))s audioT=\(Int(targetAudioT))s \(AudioEngine.shared.debugSummary)")
        return ["state": "resign", "seq": seq, "handoff": "prepare"]
    }

    /// Called synchronously from `UIApplication.didEnterBackgroundNotification`.
    /// When a paired YouTube video is playing (or armed in `willResignActive`) and not in fullscreen/PiP,
    /// starts the matching podcast immediately in native AVPlayer so iOS keeps background audio alive.
    func handleAppBackground(webInFullscreenOrPiP: Bool) -> [String: Any] {
        prepResumeWork?.cancel()
        prepResumeWork = nil
        handoffSeq += 1
        let seq = handoffSeq
        let ytActiveOrResuming = handoffPrepared || checkpoint.ytPlaying || checkpoint.ytResuming
        record("app", "bg seq=\(seq) pip=\(webInFullscreenOrPiP) prep=\(handoffPrepared) ytPlaying=\(checkpoint.ytPlaying) handoff=\(checkpoint.handoffEnabled) paired=\(checkpoint.pairedAudioId != nil)")
        if webInFullscreenOrPiP {
            if handoffPrepared { AudioEngine.shared.stopSilenceBridge() }
            handoffPrepared = false
            return ["state": "background", "seq": seq, "pip": true]
        }
        guard checkpoint.handoffEnabled,
              ytActiveOrResuming,
              let pid = checkpoint.pairedAudioId,
              let uStr = checkpoint.pairedAudioUrl,
              let url = URL(string: uStr), url.isWebURL else {
            if handoffPrepared { AudioEngine.shared.stopSilenceBridge() }
            handoffPrepared = false
            return ["state": "background", "seq": seq, "pip": false]
        }

        // Guard streaming startup with a short background task until audio actually renders.
        beginBgTask()
        let rewind = 0.75
        let ytNow = liveYtTime
        let targetAudioT = max(0, ytNow + checkpoint.syncOffset - rewind)
        interrupted = false
        handoffPrepared = false
        handoffInterruptRecovered = false
        checkpoint.handoffActive = true
        checkpoint.handoffAudioStart = targetAudioT
        checkpoint.handoffStartedAt = Date().timeIntervalSince1970
        checkpoint.ytResuming = false
        checkpoint.ytPlaying = false

        AudioEngine.shared.handoffPlay(
            url: url,
            key: pid,
            at: targetAudioT,
            rate: checkpoint.pairedRate,
            title: checkpoint.pairedTitle,
            artist: checkpoint.pairedShow,
            art: checkpoint.pairedArt,
            fadeIn: 0.28
        )
        resetWatchdogState(at: targetAudioT)
        startWatchdog()
        record("handoff", "yt->pod seq=\(seq) key=\(short(pid)) ytT=\(Int(ytNow))s audioT=\(Int(targetAudioT))s off=\(Int(checkpoint.syncOffset))s \(AudioEngine.shared.debugSummary)")
        persist(force: true)

        return [
            "state": "background",
            "seq": seq,
            "pip": false,
            "handoff": "to-audio",
            "audioId": pid,
            "audioT": targetAudioT,
            "ytT": ytNow,
        ]
    }

    /// Called from `UIApplication.didBecomeActiveNotification` when the user unlocks / returns to Feed Me.
    func handleAppForeground(canResumeWeb: Bool) -> [String: Any] {
        prepResumeWork?.cancel()
        prepResumeWork = nil
        handoffSeq += 1
        let seq = handoffSeq
        endBgTask()
        lastIgnoredBgKey = nil
        let wasPreparedOnly = handoffPrepared && !checkpoint.handoffActive
        record("app", "fg seq=\(seq) handoffActive=\(checkpoint.handoffActive) prepOnly=\(wasPreparedOnly) intent=\(AudioEngine.shared.intent.rawValue) nativePaused=\(AudioEngine.shared.isPaused) webReady=\(canResumeWeb)")
        if wasPreparedOnly {
            // Debounce by 350 ms AND keep `handoffPrepared = true` during the window: on iPhones with Side-Button
            // Apple Pay, pressing Lock briefly blinks willResignActive → didBecomeActive (~25–30 ms) → didEnterBackground
            // (often without a second willResignActive). Keeping `handoffPrepared` armed ensures didEnterBackground still
            // hands off to the podcast instead of aborting!
            let resume = canResumeWeb && checkpoint.autoResumeVideo && checkpoint.readerOnPaired
            let ytArticleId = checkpoint.ytArticleId ?? ""
            let videoId = checkpoint.ytVideoId ?? ""
            let audioId = checkpoint.pairedAudioId ?? ""
            let ytT = checkpoint.ytTime
            let audioT = checkpoint.ytTime + checkpoint.syncOffset
            let work = DispatchWorkItem { [weak self] in
                guard let self else { return }
                self.prepResumeWork = nil
                guard UIApplication.shared.applicationState == .active,
                      !self.checkpoint.handoffActive,
                      self.handoffPrepared else { return }
                self.handoffPrepared = false
                AudioEngine.shared.setWebVideoActive(true)
                self.handoffSeq += 1
                let dSeq = self.handoffSeq
                self.record("handoff", "prep-cancel-resume seq=\(dSeq) ytT=\(Int(ytT))s")
                self.onDeferredAppEvent?([
                    "state": "foreground",
                    "seq": dSeq,
                    "handoff": "to-video",
                    "resume": resume,
                    "ytArticleId": ytArticleId,
                    "videoId": videoId,
                    "audioId": audioId,
                    "videoT": ytT,
                    "audioT": audioT,
                ])
            }
            prepResumeWork = work
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.35, execute: work)
            return ["state": "foreground", "seq": seq, "prepPending": true]
        }
        handoffPrepared = false
        guard checkpoint.handoffActive else {
            return ["state": "foreground", "seq": seq]
        }

        let audioPos = AudioEngine.shared.currentPosition
        let wasPlaying = !AudioEngine.shared.isPaused && nativePlaying && !interrupted
        let ytArticleId = checkpoint.ytArticleId ?? ""
        let videoId = checkpoint.ytVideoId ?? ""
        let audioId = checkpoint.pairedAudioId ?? ""
        let rewind = wasPlaying ? 0.5 : 0.0
        let targetVideoT = max(0, audioPos - checkpoint.syncOffset - rewind)
        checkpoint.handoffActive = false

        if wasPlaying && canResumeWeb && checkpoint.autoResumeVideo && checkpoint.readerOnPaired {
            checkpoint.ytResuming = true
            checkpoint.ytTime = targetVideoT
            stopWatchdog()
            AudioEngine.shared.stopSilenceBridge()
            AudioEngine.shared.handoffFadeOutAndYield(duration: 0.22)
            record("handoff", "pod->yt seq=\(seq) resume audioT=\(Int(audioPos))s ytT=\(Int(targetVideoT))s")
            persist(force: true)
            return [
                "state": "foreground",
                "seq": seq,
                "handoff": "to-video",
                "resume": true,
                "ytArticleId": ytArticleId,
                "videoId": videoId,
                "audioId": audioId,
                "videoT": targetVideoT,
                "audioT": audioPos,
            ]
        } else if !wasPlaying {
            // User paused from AirPods / Lock Screen while locked (or interrupted without resume): stay quiet, sync both timestamps.
            AudioEngine.shared.stopSilenceBridge()
            checkpoint.ytTime = targetVideoT
            record("handoff", "pod->yt seq=\(seq) sync-paused audioT=\(Int(audioPos))s ytT=\(Int(targetVideoT))s")
            persist(force: true)
            return [
                "state": "foreground",
                "seq": seq,
                "handoff": "sync-paused",
                "resume": false,
                "ytArticleId": ytArticleId,
                "videoId": videoId,
                "audioId": audioId,
                "videoT": targetVideoT,
                "audioT": audioPos,
            ]
        } else {
            // Podcast still playing and user returned to another screen (or WebContent reloaded / autoResumeVideo off): keep podcast playing.
            record("handoff", "kept-audio seq=\(seq) audioT=\(Int(audioPos))s readerOnPaired=\(checkpoint.readerOnPaired) webReady=\(canResumeWeb)")
            persist(force: true)
            return [
                "state": "foreground",
                "seq": seq,
                "handoff": "kept-audio",
                "resume": false,
                "ytArticleId": ytArticleId,
                "videoId": videoId,
                "audioId": audioId,
                "videoT": targetVideoT,
                "audioT": audioPos,
            ]
        }
    }

    // MARK: Session, Route & Network Guardians

    private func onInterruption(_ n: Notification) {
        guard let info = n.userInfo,
              let raw = info[AVAudioSessionInterruptionTypeKey] as? UInt,
              let type = AVAudioSession.InterruptionType(rawValue: raw) else { return }
        switch type {
        case .began:
            var reasonDesc = ""
            if let rRaw = info[AVAudioSessionInterruptionReasonKey] as? UInt,
               let r = AVAudioSession.InterruptionReason(rawValue: rRaw) {
                switch r {
                case .default: reasonDesc = " reason=default"
                case .appWasSuspended: reasonDesc = " reason=appWasSuspended"
                case .builtInMicMuted: reasonDesc = " reason=micMuted"
                case .routeDisconnected: reasonDesc = " reason=routeDisconnected"
                @unknown default: reasonDesc = " reason=\(rRaw)"
                }
            }
            // Only mark interrupted when native AVPlayer owns audio (WKWebView's GPU process has its own AVAudioSession
            // and fires .began in the app process when YouTube starts playing).
            let engine = owner, intent = ownerIntent
            if nativePlaying {
                interrupted = true
                AudioEngine.shared.stopSilenceBridge()
                stopWatchdog()
            }
            record("interrupt", "began engine=\(engine.rawValue) intent=\(intent.rawValue)\(reasonDesc)")
            // If WebKit.GPU fires a stray dying-gasp interruption within the first 4 s of Pocket Handoff while locked,
            // attempt one clean reclaim 0.9 s later (a real phone call will simply decline setActive cleanly).
            let sinceHandoff = Date().timeIntervalSince1970 - checkpoint.handoffStartedAt
            if nativePlaying, checkpoint.handoffActive,
               !handoffInterruptRecovered, sinceHandoff >= 0, sinceHandoff < 4.0 {
                handoffInterruptRecovered = true
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.9) { [weak self] in
                    guard let self, self.nativePlaying, self.checkpoint.handoffActive,
                          AudioEngine.shared.isPaused else { return }
                    self.interrupted = false
                    self.record("recover", "post-handoff-interrupt-reclaim")
                    AudioEngine.shared.resumeFromDoctor()
                }
            }
        case .ended:
            interrupted = false
            let optsRaw = info[AVAudioSessionInterruptionOptionKey] as? UInt ?? 0
            let shouldResume = AVAudioSession.InterruptionOptions(rawValue: optsRaw).contains(.shouldResume)
            record("interrupt", "ended shouldResume=\(shouldResume) engine=\(owner.rawValue) intent=\(ownerIntent.rawValue)")
            if nativePlaying {
                if shouldResume {
                    resetWatchdogState(at: AudioEngine.shared.currentPosition)
                    AudioEngine.shared.resumeFromDoctor()
                    emitStatus("resumed", detail: "Resumed after interruption")
                } else {
                    // Another app (e.g. Spotify/Music) took audio or iOS declined resume: do not hijack it back.
                    AudioEngine.shared.stopSilenceBridge()
                    AudioEngine.shared.pause(userInitiated: false)
                    persist(force: true)
                }
            }
        @unknown default:
            break
        }
    }

    private func onRouteChange(_ n: Notification) {
        let raw = n.userInfo?[AVAudioSessionRouteChangeReasonKey] as? UInt ?? 0
        let reason = AVAudioSession.RouteChangeReason(rawValue: raw)
        let route = currentRouteSummary()
        let prev = checkpoint.lastRoute
        checkpoint.lastRoute = route
        lastRouteChangeAt = Date()
        record("route", "reason=\(routeReasonName(reason)) \(prev) -> \(route)")

        switch reason {
        case .oldDeviceUnavailable:
            // AirPods removed or Bluetooth disconnected: respect iOS's pause so audio never blasts from the speaker.
            if nativePlaying || handoffPrepared {
                AudioEngine.shared.stopSilenceBridge()
                if nativePlaying {
                    AudioEngine.shared.pause(userInitiated: false)
                    persist(force: true)
                }
            }
            emitStatus("route-unplugged", detail: route)
        case .newDeviceAvailable, .override, .categoryChange:
            // Transient Bluetooth / route re-negotiation while user intended playback (never during an active call/Siri).
            if !interrupted, nativePlaying, AudioEngine.shared.isPaused {
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.6) { [weak self] in
                    guard let self, !self.interrupted, self.nativePlaying, AudioEngine.shared.isPaused else { return }
                    self.record("recover", "route-blip resume (\(route))")
                    AudioEngine.shared.resumeFromDoctor()
                }
            }
        default:
            break
        }
    }

    private func onMediaServicesReset(_ n: Notification) {
        interrupted = false
        record("session", "mediaServicesWereReset engine=\(owner.rawValue) intent=\(ownerIntent.rawValue)")
        let resume = nativePlaying
        if resume {
            resetWatchdogState(at: AudioEngine.shared.currentPosition)
            startWatchdog()
        }
        AudioEngine.shared.handleMediaServicesReset(shouldResume: resume)
        emitStatus("media-reset", detail: "Audio service restarted")
    }

    private func onNetworkChanged(online: Bool, kind: String) {
        let prev = checkpoint.lastNetKind
        checkpoint.lastNetKind = kind
        record("net", "\(prev) -> \(kind) online=\(online)")
        guard online, !interrupted, nativePlaying,
              AudioEngine.shared.currentKey != nil,
              !AudioEngine.shared.isPlayingLocalFile else { return }
        // A fresh network path (e.g. tunnel → 5G or Wi-Fi → 5G) resets prior stall exhaustion.
        stallAttempts = 0
        nextRetryAt = .distantPast
        lastProgressAt = Date()
        startWatchdog()
        let before = AudioEngine.shared.currentPosition
        DispatchQueue.main.asyncAfter(deadline: .now() + 3.0) { [weak self] in
            guard let self, !self.interrupted, self.nativePlaying else { return }
            let after = AudioEngine.shared.currentPosition
            if abs(after - before) < 0.35 {
                self.record("stall", "frozen after net switch \(prev)->\(kind) at \(Int(after))s")
                self.attemptNativeRecovery(trigger: "net-\(prev)-to-\(kind)", forceRebuild: true)
            }
        }
    }

    // MARK: Stall Watchdog

    private func resetWatchdogState(at pos: Double) {
        stallSince = nil
        stallAttempts = 0
        nextRetryAt = .distantPast
        lastProgressAt = Date()
        lastProgressTime = pos
        playingAnchorTime = -1
    }

    private func startWatchdog() {
        guard watchdogTimer == nil else { return }
        let t = Timer.scheduledTimer(withTimeInterval: 2.0, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.watchdogTick() }
        }
        RunLoop.main.add(t, forMode: .common)
        watchdogTimer = t
    }

    private func stopWatchdog() {
        watchdogTimer?.invalidate()
        watchdogTimer = nil
        stallSince = nil
    }

    private func watchdogTick() {
        guard nativePlaying, !interrupted,
              AudioEngine.shared.currentKey != nil else {
            stopWatchdog()
            return
        }
        guard NetState.shared.state["online"] == true || AudioEngine.shared.isPlayingLocalFile else { return }
        let now = Date()
        let stalledFor = now.timeIntervalSince(lastProgressAt)
        if stalledFor >= 6.0 && now >= nextRetryAt {
            if stalledFor > 300.0 {
                // App was OS-suspended for >5 minutes: do not unexpectedly blast stale audio on wake.
                record("recover", "stale-suspend-\(Int(stalledFor))s paused")
                AudioEngine.shared.stopSilenceBridge()
                AudioEngine.shared.pause(userInitiated: false)
                stopWatchdog()
                persist(force: true)
                return
            }
            if checkpoint.handoffActive && UIApplication.shared.applicationState != .background {
                // Foreground return is in progress; let handleAppForeground decide whether to resume video or keep audio.
                return
            }
            if stalledFor >= 60.0 {
                // App woke after a short suspension: rebuild directly instead of a stale nudge.
                attemptNativeRecovery(trigger: "wake-resume-\(Int(stalledFor))s", forceRebuild: true)
            } else {
                attemptNativeRecovery(trigger: "watchdog-\(Int(stalledFor))s", forceRebuild: false)
            }
        }
    }

    private func attemptNativeRecovery(trigger: String, forceRebuild: Bool) {
        let now = Date()
        guard !interrupted, now >= nextRetryAt else { return }
        guard stallAttempts < Self.maxStallAttempts else {
            record("recover", "gave-up after \(stallAttempts) attempts (\(trigger)) \(AudioEngine.shared.debugSummary)")
            AudioEngine.shared.stopSilenceBridge()
            stopWatchdog()
            emitStatus("stall-failed", detail: "Stream stalled")
            return
        }
        stallAttempts += 1
        checkpoint.recoveryCount += 1
        let backoff: TimeInterval = stallAttempts == 1 ? 4.0 : stallAttempts == 2 ? 7.0 : 12.0
        nextRetryAt = now.addingTimeInterval(backoff)
        if stallAttempts == 1 && !forceRebuild {
            record("recover", "attempt 1 nudge (\(trigger)) t=\(Int(AudioEngine.shared.currentPosition))s \(AudioEngine.shared.debugSummary)")
            AudioEngine.shared.doctorNudge()
        } else {
            record("recover", "attempt \(stallAttempts) rebuild (\(trigger)) t=\(Int(AudioEngine.shared.currentPosition))s \(AudioEngine.shared.debugSummary)")
            AudioEngine.shared.doctorRebuild()
        }
        persist(force: true)
        emitStatus("recovering", detail: "Recovering stream (\(stallAttempts)/\(Self.maxStallAttempts))")
    }

    // MARK: helpers

    private func beginBgTask() {
        endBgTask()
        var taskId: UIBackgroundTaskIdentifier = .invalid
        taskId = UIApplication.shared.beginBackgroundTask(withName: "FeedMePocketHandoff") { [weak self] in
            // UIKit invokes expiration handlers on the main thread and requires synchronous endBackgroundTask before return.
            MainActor.assumeIsolated {
                if let self, self.bgTask == taskId {
                    self.endBgTask()
                } else if taskId != .invalid {
                    UIApplication.shared.endBackgroundTask(taskId)
                }
            }
        }
        bgTask = taskId
        let w = DispatchWorkItem { [weak self] in self?.endBgTask() }
        bgTaskWork = w
        DispatchQueue.main.asyncAfter(deadline: .now() + 15, execute: w)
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

    private func emitStatus(_ status: String, detail: String) {
        guard UIApplication.shared.applicationState == .active else { return }
        onEvent?(["status": status, "detail": detail, "recoveries": checkpoint.recoveryCount])
    }

    private func persist(force: Bool = false) {
        let now = Date()
        guard force || now.timeIntervalSince(lastPersist) > 5 else { return }
        lastPersist = now
        if let d = try? JSONEncoder().encode(checkpoint) { UserDefaults.standard.set(d, forKey: Self.checkpointKey) }
        if let d = try? JSONEncoder().encode(Array(log.suffix(Self.persistLogCount))) { UserDefaults.standard.set(d, forKey: Self.logKey) }
    }

    private func currentRouteSummary() -> String {
        let outs = AVAudioSession.sharedInstance().currentRoute.outputs
        if outs.isEmpty { return "none" }
        return outs.map { "\($0.portType.rawValue)(\($0.portName))" }.joined(separator: ",")
    }

    private func routeReasonName(_ r: AVAudioSession.RouteChangeReason?) -> String {
        switch r {
        case .newDeviceAvailable: return "newDevice"
        case .oldDeviceUnavailable: return "oldDeviceUnavailable"
        case .categoryChange: return "categoryChange"
        case .override: return "override"
        case .wakeFromSleep: return "wakeFromSleep"
        case .noSuitableRouteForCategory: return "noRoute"
        case .routeConfigurationChange: return "configChange"
        default: return "other"
        }
    }

    private func short(_ s: String?) -> String {
        guard let s, !s.isEmpty else { return "-" }
        return s.count > 16 ? String(s.prefix(16)) : s
    }
}

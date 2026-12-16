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
@MainActor
final class StreamDoctor: NSObject {
    static let shared = StreamDoctor()

    /// Emits lightweight status updates (`recover`, `handoff`, `route`, `net`) to the page when active.
    var onEvent: (([String: Any]) -> Void)?

    struct Checkpoint: Codable {
        var engine: String = "none"          // "none" | "native" | "yt"
        var intent: String = "paused"        // "paused" | "playing"
        var ytArticleId: String?
        var ytVideoId: String?
        var ytTime: Double = 0
        var ytDuration: Double = 0
        var ytPlaying: Bool = false
        var ytUpdatedAt: Double = 0
        var pairedAudioId: String?
        var pairedAudioUrl: String?
        var pairedTitle: String = ""
        var pairedShow: String = ""
        var pairedArt: String?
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
    private var stallSince: Date?
    private var stallAttempts = 0
    private var nextRetryAt = Date.distantPast
    private var watchdogTimer: Timer?
    private var bgTask: UIBackgroundTaskIdentifier = .invalid
    private var bgTaskWork: DispatchWorkItem?
    private var lastPersist = Date.distantPast

    private static let checkpointKey = "feedme.doctor.checkpoint"
    private static let logKey = "feedme.doctor.log"
    private static let maxLog = 120
    private static let persistLogCount = 40
    private static let maxStallAttempts = 3

    private override init() {
        if let d = UserDefaults.standard.data(forKey: Self.checkpointKey),
           let c = try? JSONDecoder().decode(Checkpoint.self, from: d) {
            var loaded = c
            // Never carry stale in-flight handoff state across a fresh app launch.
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

        let nc = NotificationCenter.default
        nc.addObserver(self, selector: #selector(onInterruption(_:)), name: AVAudioSession.interruptionNotification, object: nil)
        nc.addObserver(self, selector: #selector(onRouteChange(_:)), name: AVAudioSession.routeChangeNotification, object: nil)
        nc.addObserver(self, selector: #selector(onMediaServicesReset(_:)), name: AVAudioSession.mediaServicesWereResetNotification, object: nil)

        NetState.shared.onChange = { [weak self] state, kind in
            Task { @MainActor in self?.onNetworkChanged(online: state["online"] ?? false, kind: kind) }
        }
        record("boot", "net=\(checkpoint.lastNetKind) route=\(checkpoint.lastRoute)")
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

    func snapshot() -> [String: Any] {
        let fmt = DateFormatter()
        fmt.dateFormat = "HH:mm:ss.SSS"
        let events: [[String: Any]] = log.suffix(Self.maxLog).reversed().map { ev in
            ["ts": ev.ts, "time": fmt.string(from: Date(timeIntervalSince1970: ev.ts / 1000)), "tag": ev.tag, "detail": ev.detail]
        }
        let cp: [String: Any] = [
            "engine": checkpoint.engine,
            "intent": checkpoint.intent,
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
        func num(_ k: String) -> Double? { (args[k] as? NSNumber)?.doubleValue }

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
        if let off = num("syncOffset"), off.isFinite { checkpoint.syncOffset = off }
        if let he = args["handoffEnabled"] as? Bool { checkpoint.handoffEnabled = he }
        if let ar = args["autoResumeVideo"] as? Bool { checkpoint.autoResumeVideo = ar }
        if let on = args["readerOnPaired"] as? Bool { checkpoint.readerOnPaired = on }

        if ytPlaying {
            checkpoint.engine = "yt"
            checkpoint.intent = "playing"
            checkpoint.handoffActive = false
            stopWatchdog()
            if !wasYtPlaying {
                record("yt", "playing v=\(checkpoint.ytVideoId ?? "-") t=\(Int(checkpoint.ytTime))s paired=\(pairedId != nil)")
            }
            // Pre-warm the paired podcast episode silently in AVPlayer so lock-screen handoff is near-instant.
            if checkpoint.handoffEnabled, let pid = pairedId, let uStr = pairedUrl, let u = URL(string: uStr), u.isWebURL {
                let target = max(0, checkpoint.ytTime + checkpoint.syncOffset)
                AudioEngine.shared.prewarm(url: u, key: pid, at: target, title: checkpoint.pairedTitle, artist: checkpoint.pairedShow, art: checkpoint.pairedArt)
            }
        } else if wasYtPlaying && !checkpoint.handoffActive {
            if checkpoint.engine == "yt" { checkpoint.intent = "paused" }
            record("yt", "paused v=\(checkpoint.ytVideoId ?? "-") t=\(Int(checkpoint.ytTime))s")
        }
        persist(force: ytPlaying != wasYtPlaying)
    }

    // MARK: Native AudioEngine hooks

    func nativeWillPlay(key: String?) {
        checkpoint.engine = "native"
        checkpoint.intent = "playing"
        stallSince = nil
        stallAttempts = 0
        lastProgressAt = Date()
        lastProgressTime = AudioEngine.shared.currentPosition
        startWatchdog()
        record("native", "play key=\(short(key)) t=\(Int(lastProgressTime))s")
        persist(force: true)
    }

    func nativePaused(userInitiated: Bool, key: String?) {
        if userInitiated {
            checkpoint.intent = "paused"
            stopWatchdog()
            record("native", "pause-user key=\(short(key)) t=\(Int(AudioEngine.shared.currentPosition))s")
            persist(force: true)
        } else {
            record("native", "pause-sys key=\(short(key)) t=\(Int(AudioEngine.shared.currentPosition))s")
        }
    }

    func nativeUnloaded() {
        if checkpoint.engine == "native" {
            checkpoint.engine = "none"
            checkpoint.intent = "paused"
        }
        checkpoint.handoffActive = false
        stopWatchdog()
        endBgTask()
        record("native", "unload")
        persist(force: true)
    }

    func nativeEnded() {
        checkpoint.intent = "paused"
        checkpoint.handoffActive = false
        stopWatchdog()
        endBgTask()
        record("native", "ended")
        persist(force: true)
    }

    func nativeProgress(time: Double, waitingReason: AVPlayer.WaitingReason?) {
        guard checkpoint.engine == "native", checkpoint.intent == "playing" else { return }
        let now = Date()
        if lastProgressTime < 0 || abs(time - lastProgressTime) >= 0.35 {
            lastProgressTime = time
            lastProgressAt = now
            stallSince = nil
            if stallAttempts > 0 {
                record("recover", "resumed at \(Int(time))s after \(stallAttempts) attempt(s)")
                stallAttempts = 0
            }
            endBgTask()
            return
        }
        if waitingReason != nil, stallSince == nil {
            stallSince = now
            record("stall", "waiting reason=\(waitingReason?.rawValue ?? "?") t=\(Int(time))s")
        }
    }

    func nativeStalled() {
        guard checkpoint.engine == "native", checkpoint.intent == "playing" else { return }
        if stallSince == nil { stallSince = Date() }
        record("stall", "playbackStalled t=\(Int(AudioEngine.shared.currentPosition))s net=\(NetState.shared.interfaceKind)")
        attemptNativeRecovery(trigger: "playbackStalled")
    }

    func nativeItemFailed(_ message: String) {
        record("error", "itemFailed: \(message)")
        guard checkpoint.engine == "native", checkpoint.intent == "playing" else { return }
        attemptNativeRecovery(trigger: "itemFailed")
    }

    // MARK: Pocket Handoff (background / foreground)

    /// Called synchronously from `UIApplication.didEnterBackgroundNotification`.
    /// When a paired YouTube video is playing (and not in fullscreen/PiP), starts the matching podcast
    /// immediately in native AVPlayer so iOS keeps background audio alive without waiting on WebKit.
    func handleAppBackground(webInFullscreenOrPiP: Bool) -> [String: Any] {
        record("app", "bg pip=\(webInFullscreenOrPiP) ytPlaying=\(checkpoint.ytPlaying) handoff=\(checkpoint.handoffEnabled) paired=\(checkpoint.pairedAudioId != nil)")
        if webInFullscreenOrPiP {
            return ["state": "background", "pip": true]
        }
        guard checkpoint.handoffEnabled,
              checkpoint.ytPlaying,
              let pid = checkpoint.pairedAudioId,
              let uStr = checkpoint.pairedAudioUrl,
              let url = URL(string: uStr), url.isWebURL else {
            return ["state": "background", "pip": false]
        }

        // Guard streaming startup with a short background task until audio actually renders.
        beginBgTask()
        let rewind = 2.0
        let targetAudioT = max(0, checkpoint.ytTime + checkpoint.syncOffset - rewind)
        checkpoint.handoffActive = true
        checkpoint.handoffAudioStart = targetAudioT
        checkpoint.handoffStartedAt = Date().timeIntervalSince1970
        checkpoint.engine = "native"
        checkpoint.intent = "playing"
        checkpoint.ytPlaying = false

        AudioEngine.shared.handoffPlay(
            url: url,
            key: pid,
            at: targetAudioT,
            title: checkpoint.pairedTitle,
            artist: checkpoint.pairedShow,
            art: checkpoint.pairedArt,
            fadeIn: 0.28
        )
        startWatchdog()
        record("handoff", "yt->pod key=\(short(pid)) ytT=\(Int(checkpoint.ytTime))s audioT=\(Int(targetAudioT))s off=\(Int(checkpoint.syncOffset))s")
        persist(force: true)

        return [
            "state": "background",
            "pip": false,
            "handoff": "to-audio",
            "audioId": pid,
            "audioT": targetAudioT,
            "ytT": checkpoint.ytTime,
        ]
    }

    /// Called from `UIApplication.didBecomeActiveNotification` when the user unlocks / returns to Feed Me.
    func handleAppForeground() -> [String: Any] {
        endBgTask()
        record("app", "fg handoffActive=\(checkpoint.handoffActive) intent=\(checkpoint.intent) nativePaused=\(AudioEngine.shared.isPaused)")
        guard checkpoint.handoffActive else {
            return ["state": "foreground"]
        }

        let audioPos = AudioEngine.shared.currentPosition
        let wasPlaying = !AudioEngine.shared.isPaused && checkpoint.intent == "playing"
        let ytArticleId = checkpoint.ytArticleId ?? ""
        let videoId = checkpoint.ytVideoId ?? ""
        let audioId = checkpoint.pairedAudioId ?? ""
        let rewind = wasPlaying ? 1.5 : 0.0
        let targetVideoT = max(0, audioPos - checkpoint.syncOffset - rewind)
        checkpoint.handoffActive = false

        if wasPlaying && checkpoint.autoResumeVideo && checkpoint.readerOnPaired {
            checkpoint.engine = "yt"
            checkpoint.intent = "playing"
            checkpoint.ytTime = targetVideoT
            stopWatchdog()
            AudioEngine.shared.handoffFadeOutAndYield(duration: 0.22)
            record("handoff", "pod->yt resume audioT=\(Int(audioPos))s ytT=\(Int(targetVideoT))s")
            persist(force: true)
            return [
                "state": "foreground",
                "handoff": "to-video",
                "resume": true,
                "ytArticleId": ytArticleId,
                "videoId": videoId,
                "audioId": audioId,
                "videoT": targetVideoT,
                "audioT": audioPos,
            ]
        } else if !wasPlaying {
            // User paused from AirPods / Lock Screen while locked: stay quiet, just sync both timestamps.
            checkpoint.ytTime = targetVideoT
            record("handoff", "pod->yt sync-paused audioT=\(Int(audioPos))s ytT=\(Int(targetVideoT))s")
            persist(force: true)
            return [
                "state": "foreground",
                "handoff": "sync-paused",
                "resume": false,
                "ytArticleId": ytArticleId,
                "videoId": videoId,
                "audioId": audioId,
                "videoT": targetVideoT,
                "audioT": audioPos,
            ]
        } else {
            // Podcast still playing and user returned to another screen (or autoResumeVideo is off): keep podcast playing.
            record("handoff", "kept-audio audioT=\(Int(audioPos))s readerOnPaired=\(checkpoint.readerOnPaired)")
            persist(force: true)
            return [
                "state": "foreground",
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

    @objc private func onInterruption(_ n: Notification) {
        guard let info = n.userInfo,
              let raw = info[AVAudioSessionInterruptionTypeKey] as? UInt,
              let type = AVAudioSession.InterruptionType(rawValue: raw) else { return }
        switch type {
        case .began:
            record("interrupt", "began engine=\(checkpoint.engine) intent=\(checkpoint.intent)")
        case .ended:
            let optsRaw = info[AVAudioSessionInterruptionOptionKey] as? UInt ?? 0
            let shouldResume = AVAudioSession.InterruptionOptions(rawValue: optsRaw).contains(.shouldResume)
            record("interrupt", "ended shouldResume=\(shouldResume) engine=\(checkpoint.engine) intent=\(checkpoint.intent)")
            if checkpoint.engine == "native", checkpoint.intent == "playing", shouldResume {
                AudioEngine.shared.resumeFromDoctor()
                emitStatus("resumed", detail: "Resumed after interruption")
            }
        @unknown default:
            break
        }
    }

    @objc private func onRouteChange(_ n: Notification) {
        let raw = n.userInfo?[AVAudioSessionRouteChangeReasonKey] as? UInt ?? 0
        let reason = AVAudioSession.RouteChangeReason(rawValue: raw)
        let route = currentRouteSummary()
        let prev = checkpoint.lastRoute
        checkpoint.lastRoute = route
        record("route", "reason=\(routeReasonName(reason)) \(prev) -> \(route)")

        switch reason {
        case .oldDeviceUnavailable:
            // AirPods removed or Bluetooth disconnected: respect iOS's pause so audio never blasts from the speaker.
            if checkpoint.engine == "native" {
                checkpoint.intent = "paused"
                stopWatchdog()
                persist(force: true)
            }
            emitStatus("route-unplugged", detail: route)
        case .newDeviceAvailable, .override, .categoryChange:
            // Transient Bluetooth / route re-negotiation while user intended playback: verify stream didn't stall.
            if checkpoint.engine == "native", checkpoint.intent == "playing", AudioEngine.shared.isPaused {
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.6) { [weak self] in
                    guard let self, self.checkpoint.engine == "native", self.checkpoint.intent == "playing", AudioEngine.shared.isPaused else { return }
                    self.record("recover", "route-blip resume (\(route))")
                    AudioEngine.shared.resumeFromDoctor()
                }
            }
        default:
            break
        }
    }

    @objc private func onMediaServicesReset(_ n: Notification) {
        record("session", "mediaServicesWereReset engine=\(checkpoint.engine) intent=\(checkpoint.intent)")
        AudioEngine.shared.handleMediaServicesReset(shouldResume: checkpoint.engine == "native" && checkpoint.intent == "playing")
        emitStatus("media-reset", detail: "Audio service restarted")
    }

    private func onNetworkChanged(online: Bool, kind: String) {
        let prev = checkpoint.lastNetKind
        checkpoint.lastNetKind = kind
        record("net", "\(prev) -> \(kind) online=\(online)")
        guard online, checkpoint.engine == "native", checkpoint.intent == "playing",
              !AudioEngine.shared.isPlayingLocalFile else { return }
        // Give AVPlayer 3 seconds to survive a Wi-Fi ↔ 5G switch on its own; if frozen, rebuild cleanly.
        let before = AudioEngine.shared.currentPosition
        DispatchQueue.main.asyncAfter(deadline: .now() + 3.0) { [weak self] in
            guard let self, self.checkpoint.engine == "native", self.checkpoint.intent == "playing" else { return }
            let after = AudioEngine.shared.currentPosition
            if abs(after - before) < 0.35 {
                self.record("stall", "frozen after net switch \(prev)->\(kind) at \(Int(after))s")
                self.attemptNativeRecovery(trigger: "net-\(prev)-to-\(kind)")
            }
        }
    }

    // MARK: Stall Watchdog

    private func startWatchdog() {
        guard watchdogTimer == nil else { return }
        let t = Timer.scheduledTimer(withTimeInterval: 2.0, repeats: true) { [weak self] _ in
            Task { @MainActor in self?.watchdogTick() }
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
        guard checkpoint.engine == "native", checkpoint.intent == "playing" else {
            stopWatchdog()
            return
        }
        guard NetState.shared.state["online"] == true || AudioEngine.shared.isPlayingLocalFile else { return }
        let now = Date()
        let stalledFor = now.timeIntervalSince(lastProgressAt)
        if stalledFor >= 6.0 && now >= nextRetryAt {
            attemptNativeRecovery(trigger: "watchdog-\(Int(stalledFor))s")
        }
    }

    private func attemptNativeRecovery(trigger: String) {
        let now = Date()
        guard now >= nextRetryAt else { return }
        guard stallAttempts < Self.maxStallAttempts else {
            record("recover", "gave-up after \(stallAttempts) attempts (\(trigger))")
            stopWatchdog()
            emitStatus("stall-failed", detail: "Stream stalled")
            return
        }
        stallAttempts += 1
        checkpoint.recoveryCount += 1
        let backoff: TimeInterval = stallAttempts == 1 ? 4.0 : stallAttempts == 2 ? 7.0 : 12.0
        nextRetryAt = now.addingTimeInterval(backoff)
        if stallAttempts == 1 {
            record("recover", "attempt 1 nudge (\(trigger)) t=\(Int(AudioEngine.shared.currentPosition))s")
            AudioEngine.shared.doctorNudge()
        } else {
            record("recover", "attempt \(stallAttempts) rebuild (\(trigger)) t=\(Int(AudioEngine.shared.currentPosition))s")
            AudioEngine.shared.doctorRebuild()
        }
        persist(force: true)
        emitStatus("recovering", detail: "Recovering stream (\(stallAttempts)/\(Self.maxStallAttempts))")
    }

    // MARK: helpers

    private func beginBgTask() {
        endBgTask()
        bgTask = UIApplication.shared.beginBackgroundTask(withName: "FeedMePocketHandoff") { [weak self] in
            Task { @MainActor in self?.endBgTask() }
        }
        let w = DispatchWorkItem { [weak self] in self?.endBgTask() }
        bgTaskWork = w
        DispatchQueue.main.asyncAfter(deadline: .now() + 15, execute: w)
    }

    private func endBgTask() {
        bgTaskWork?.cancel()
        bgTaskWork = nil
        if bgTask != .invalid {
            UIApplication.shared.endBackgroundTask(bgTask)
            bgTask = .invalid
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

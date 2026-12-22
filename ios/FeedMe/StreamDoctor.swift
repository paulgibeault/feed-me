import AVFoundation
import UIKit

/// Who has the audio: the native player, the YouTube video in the page, or nothing. For the log and the page's
/// Stream Doctor dialog; the names are the ones the log has always used.
enum AudioOwner: String {
    case none, native, yt
}

/// Local-first playback health monitor and on-device Flight Recorder:
/// 1. Stall & Network-Handoff Watchdog: recovers stalled AVPlayer streams (e.g. Wi-Fi → 5G) with bounded backoff.
/// 2. Flight Recorder: a local-only ring buffer of timestamped media events for diagnosing real-device AirPods runs.
/// The audio session (interruptions, route changes, media-services reset) is AudioEngine's; Pocket Handoff is
/// PocketHandoff.swift.
@MainActor
final class StreamDoctor: NSObject {
    static let shared = StreamDoctor()

    /// Emits lightweight status updates (`recover`, `route`, `net`) to the page when active.
    var onEvent: (([String: Any]) -> Void)?

    struct Checkpoint: Codable {
        var recoveryCount: Int = 0
        var lastNetKind: String = "unknown"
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
    private var lastPersist = Date.distantPast

    private static let checkpointKey = "feedme.doctor.checkpoint"
    private static let logKey = "feedme.doctor.log"
    private static let maxLog = 120
    private static let persistLogCount = 40
    private static let maxStallAttempts = 3

    private override init() {
        if let d = UserDefaults.standard.data(forKey: Self.checkpointKey),
           let c = try? JSONDecoder().decode(Checkpoint.self, from: d) {
            checkpoint = c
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
        NetState.shared.onChange = { [weak self] state, kind in
            Task { @MainActor in self?.onNetworkChanged(online: state["online"] ?? false, kind: kind) }
        }
        record("boot", "net=\(checkpoint.lastNetKind) route=\(AudioEngine.routeSummary())")
    }

    /// The native player plays, or should (stalled, buffering, starting).
    private var nativePlaying: Bool { AudioEngine.shared.intent == .playing }

    /// Who has the audio now.
    var owner: AudioOwner {
        let a = AudioEngine.shared
        if a.intent == .playing { return .native }
        if PocketHandoff.shared.pair.ytWanted { return .yt }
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
        PocketHandoff.shared.reset()
        checkpoint = Checkpoint()
        checkpoint.lastNetKind = NetState.shared.interfaceKind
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
        var cp: [String: Any] = [
            "engine": owner.rawValue,
            "intent": ownerIntent.rawValue,
            "session": AudioEngine.shared.session.rawValue,
            "recoveries": checkpoint.recoveryCount,
            "net": NetState.shared.interfaceKind,
            "route": AudioEngine.routeSummary(),
            "nativeKey": AudioEngine.shared.currentKey ?? "",
            "nativePaused": AudioEngine.shared.isPaused,
            "nativeTime": Int(AudioEngine.shared.currentPosition),
        ]
        cp.merge(PocketHandoff.shared.snapshot) { a, _ in a }
        return ["checkpoint": cp, "events": events]
    }

    // MARK: Native AudioEngine hooks

    /// The native player was started: by AudioEngine.play(), a handoff (`handoff`), or AVKit's or Picture in
    /// Picture's play button (`external`). Its intent is playing (AudioEngine.intent).
    func nativeWillPlay(key: String?, external: Bool = false, handoff: Bool = false) {
        resetWatchdogState(at: AudioEngine.shared.currentPosition)
        startWatchdog()
        if !handoff { record("native", "\(external ? "play-ext" : "play") key=\(Self.short(key)) t=\(Int(lastProgressTime))s") }
        persist(force: true)
    }

    /// Playing again after an interruption or a media-services reset: the stall clock starts over.
    func nativeWillResume(at pos: Double) {
        resetWatchdogState(at: pos)
        startWatchdog()
    }

    /// A call or Siri took the audio: nothing to recover until it ends.
    func nativeInterrupted() {
        stopWatchdog()
    }

    /// The native player was paused (its intent is paused now): by the listener (`userInitiated`; `external` when it
    /// was AVKit's or Picture in Picture's button), or by the app itself (yielding to a video, a fade, a stale wake).
    func nativePaused(userInitiated: Bool, key: String?, external: Bool = false) {
        stopWatchdog()
        if userInitiated {
            persist(force: true)
            record("native", "\(external ? "pause-ext" : "pause-user") key=\(Self.short(key)) engine=\(owner.rawValue) t=\(Int(AudioEngine.shared.currentPosition))s")
        } else {
            record("native", "pause-sys key=\(Self.short(key)) t=\(Int(AudioEngine.shared.currentPosition))s")
        }
    }

    func nativeUnloaded() {
        stopWatchdog()
        record("native", "unload")
        persist(force: true)
    }

    func nativeEnded() {
        stopWatchdog()
        record("native", "ended")
        persist(force: true)
    }

    func nativeProgress(time: Double, waitingReason: AVPlayer.WaitingReason?, isActuallyPlaying: Bool) {
        guard nativePlaying, !AudioEngine.shared.isInterrupted else { return }
        let now = Date()
        guard isActuallyPlaying, waitingReason == nil else {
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
        }
    }

    func nativeStalled() {
        guard nativePlaying, !AudioEngine.shared.isInterrupted else { return }
        if stallSince == nil { stallSince = Date() }
        record("stall", "playbackStalled t=\(Int(AudioEngine.shared.currentPosition))s net=\(NetState.shared.interfaceKind)")
        attemptNativeRecovery(trigger: "playbackStalled", forceRebuild: false)
    }

    func nativeItemFailed(_ message: String) {
        record("error", "itemFailed: \(message)")
        guard nativePlaying, !AudioEngine.shared.isInterrupted else { return }
        // A failed AVPlayerItem is permanently unusable: rebuild immediately instead of wasting attempt 1 on a nudge.
        attemptNativeRecovery(trigger: "itemFailed", forceRebuild: true)
    }

    // MARK: Network

    private func onNetworkChanged(online: Bool, kind: String) {
        let prev = checkpoint.lastNetKind
        checkpoint.lastNetKind = kind
        record("net", "\(prev) -> \(kind) online=\(online)")
        guard online, !AudioEngine.shared.isInterrupted, nativePlaying,
              AudioEngine.shared.currentKey != nil,
              !AudioEngine.shared.isPlayingLocalFile else { return }
        // A fresh network path (e.g. tunnel → 5G or Wi-Fi → 5G) resets prior stall exhaustion.
        stallAttempts = 0
        nextRetryAt = .distantPast
        lastProgressAt = Date()
        startWatchdog()
        let before = AudioEngine.shared.currentPosition
        DispatchQueue.main.asyncAfter(deadline: .now() + 3.0) { [weak self] in
            guard let self, !AudioEngine.shared.isInterrupted, self.nativePlaying else { return }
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
        guard nativePlaying, !AudioEngine.shared.isInterrupted, AudioEngine.shared.currentKey != nil else {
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
                AudioEngine.shared.pause(userInitiated: false)
                stopWatchdog()
                persist(force: true)
                return
            }
            if PocketHandoff.shared.isActive && UIApplication.shared.applicationState != .background {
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
        guard !AudioEngine.shared.isInterrupted, now >= nextRetryAt else { return }
        guard stallAttempts < Self.maxStallAttempts else {
            record("recover", "gave-up after \(stallAttempts) attempts (\(trigger)) \(AudioEngine.shared.debugSummary)")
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

    func emitStatus(_ status: String, detail: String) {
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

    nonisolated static func short(_ s: String?) -> String {
        guard let s, !s.isEmpty else { return "-" }
        return s.count > 16 ? String(s.prefix(16)) : s
    }
}

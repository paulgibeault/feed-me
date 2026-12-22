import AVFoundation
import ImageIO
import MediaPlayer
import UIKit

/// What the listener wants from the native player: playing or paused. AudioEngine owns it. Its own play and pause
/// calls set it before they touch the player; anything else that starts or stops the shared `AVPlayer` (AVKit's and
/// Picture in Picture's buttons) is read from the player's rate-change reason (`rateChanged`). A pause the system makes
/// (an interruption, the app going to the background, a failed start) leaves it as it was, so recovery knows to resume.
enum PlayerIntent: String {
    case paused, playing
}

/// Plays podcast episodes natively so AirPods, the lock screen and Control Center keep working after a pause.
/// A web page can't do this on iOS: the system freezes it a few seconds after its audio stops.
///
/// The page drives it through the bridge (`audio.*`) and hears back through `onEvent`, which carries the same
/// event names as an `<audio>` element (loadedmetadata, timeupdate, play, pause, ended, error).
@MainActor
final class AudioEngine: NSObject {
    static let shared = AudioEngine()

    /// (type, state) → the page. State: url, t (seconds), d (duration), paused, rate, video.
    var onEvent: ((String, [String: Any]) -> Void)?

    private let player = AVPlayer()
    /// Shared native player so `AVPlayerViewController` can show direct video feeds without reloading.
    var avPlayer: AVPlayer { player }
    private var url: URL?
    private var upgraded = false // asked for over https in place of an http address
    private var isVideo = false
    private var webVideoActive = false // an inline web video (YouTube) owns audio right now; yield remote commands
    /// The episode loaded now, as the page names it (its web address, even when it plays from a download).
    private(set) var currentKey: String?
    private var rate: Float = 1
    private var title = "", artist = ""
    private var artwork: MPMediaItemArtwork?
    private var artURL: String?
    private var startAt: Double = 0
    private var gen = 0          // the page's number for the current load; every event carries it
    private var own = false      // the app chose the start position (already loaded, or its saved place on restore)
    private var atEnd = false    // played to the end: don't save a position, and Play starts over
    private var sleepWork: DispatchWorkItem?
    private var ready = false
    private var lastPaused = true
    private var lastSave = Date.distantPast
    private var itemObservers: [NSKeyValueObservation] = []
    private var statusObserver: NSKeyValueObservation?
    private var rateObserver: NSObjectProtocol?
    /// The listener's intent for the native player (see `PlayerIntent`).
    private(set) var intent: PlayerIntent = .paused
    private var extPauseCheck: Task<Void, Never>?
    private var endObserver: NSObjectProtocol?
    private var stallObserver: NSObjectProtocol?
    private var failEndObserver: NSObjectProtocol?
    private var fadeTimer: Timer?
    private var fadeToken = 0
    private var resumeAfterReady = false
    private var pendingFadeIn: TimeInterval = 0
    /// Short zero-PCM silent bridge that keeps CoreAudio / Bluetooth A2DP hardware IO alive across
    /// `willResignActive → didEnterBackground` until a remote handoff `AVPlayerItem` renders audio.
    private var silenceBridge: AVAudioPlayer?
    private var silenceBridgeWork: DispatchWorkItem?
    private static let silentWavData: Data = {
        let sampleRate: UInt32 = 44_100
        let channels: UInt16 = 1
        let bitsPerSample: UInt16 = 16
        let dataBytes: UInt32 = sampleRate // 0.5s * 44100 * 2 bytes
        let byteRate: UInt32 = sampleRate * UInt32(channels) * UInt32(bitsPerSample / 8)
        let blockAlign: UInt16 = channels * (bitsPerSample / 8)
        let riffSize: UInt32 = 36 + dataBytes
        var d = Data(capacity: Int(44 + dataBytes))
        func u32(_ v: UInt32) { var x = v.littleEndian; d.append(Data(bytes: &x, count: 4)) }
        func u16(_ v: UInt16) { var x = v.littleEndian; d.append(Data(bytes: &x, count: 2)) }
        d.append(contentsOf: "RIFF".utf8); u32(riffSize)
        d.append(contentsOf: "WAVE".utf8)
        d.append(contentsOf: "fmt ".utf8); u32(16); u16(1); u16(channels); u32(sampleRate); u32(byteRate); u16(blockAlign); u16(bitsPerSample)
        d.append(contentsOf: "data".utf8); u32(dataBytes)
        d.append(Data(count: Int(dataBytes))) // literal 0x0000 PCM silence
        return d
    }()

    /// Separate standby slot for Pocket Handoff pre-warming so viewing/playing a paired YouTube video
    /// never overwrites an unrelated podcast in the primary player, its `gen`, or the Listening widget.
    private struct Standby {
        let key: String
        let url: URL
        let upgraded: Bool
        let item: AVPlayerItem
        let rate: Float
        let title: String
        let artist: String
        let art: String?
        let prewarmTask: Task<Void, Never>?
    }
    private var standby: Standby?
    /// True while a Pocket Handoff episode owns the native player (prevents a `restore: true` load after a
    /// WebContent process reload from replacing the playing handoff podcast with an older mini-player episode).
    private var handoffOwned = false
    /// An episode Siri, Shortcuts or the widget started (`start`) that the page hasn't taken up yet. Until it does, the
    /// player's events carry `nativeGen`, a number the page never uses, so the page ignores them (it still has its own
    /// episode loaded, and would otherwise save this one's place, or mark it played, under that one).
    private var pinned: EpisodeInfo?
    private static let nativeGen = -1

    private static let savedKey = "feedme.audio.saved" // [url: position], survives the app being killed
    #if DEBUG
    private(set) var widgetReloads = 0 // the Listening widget reloads publish() asked for (SelfTest)
    #endif

    private override init() {
        super.init()
        player.automaticallyWaitsToMinimizeStalling = true
        statusObserver = player.observe(\.timeControlStatus, options: [.new]) { [weak self] _, _ in
            Task { @MainActor in self?.playStateChanged() }
        }
        player.addPeriodicTimeObserver(forInterval: CMTime(seconds: 0.5, preferredTimescale: 600), queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.tick() }
        }
        rateObserver = NotificationCenter.default.addObserver(forName: AVPlayer.rateDidChangeNotification, object: player, queue: .main) { [weak self] n in
            let reason = (n.userInfo?[AVPlayer.rateDidChangeReasonKey] as? AVPlayer.RateDidChangeReason)?.rawValue
            MainActor.assumeIsolated { self?.rateChanged(reason: reason) }
        }
        setUpRemoteCommands()
        setRemoteCommandsEnabled(false) // claimed only while a native episode is loaded and not yielded to web video
        let nc = NotificationCenter.default
        nc.addObserver(self, selector: #selector(foreground), name: UIApplication.willEnterForegroundNotification, object: nil)
    }

    // MARK: commands from the page

    /// Loads an episode, or keeps it if it's the one already loaded (the page reloaded; playback shouldn't stop).
    /// Starts from `at`, except when the page is reopening its episode at launch (`restore`): then the app's own
    /// saved position wins, since it kept counting while the page was frozen in the background.
    func load(url original: URL, key: String, gen g: Int, at: Double, rate r: Float, restore: Bool, video: Bool = false) -> [String: Any] {
        // Siri or the widget started an episode before the page was up: the page reopening its older one at launch
        // mustn't replace it. The page is told to show the one playing (Shortcuts.swift), and then loads that.
        if restore, let pinned, pinned.id == currentKey, key != pinned.id, player.currentItem != nil {
            Podcasts.showInPage(pinned) // again: the first word may have gone to a page that's gone
            return ["kept": true, "pinned": pinned.id]
        }
        // Protect a Pocket Handoff podcast (playing or paused) from being clobbered by playerInit()'s restore load
        // after a background WebContent process termination. While the handoff is still active, the foreground
        // payload (WebViewController.pendingForegroundPayload) aligns the page; once it has ended, nothing else will,
        // so tell the page which episode the app holds, or its mini player would show one episode and play another.
        if restore, handoffOwned, key != currentKey, player.currentItem != nil {
            if !StreamDoctor.shared.checkpoint.handoffActive, let ep = currentEpisodeInfo() { Podcasts.showInPage(ep) }
            return ["kept": true, "handoffKey": currentKey ?? ""]
        }
        pinned = nil
        handoffOwned = false
        if webVideoActive { webVideoActive = false }
        let u = original.upgradedToHTTPS // no plain http to the internet (HTTPS.swift)
        rate = r
        gen = g
        isVideo = video
        // the same episode, even if its feed has handed out a new address since
        if u == url || key == currentKey, let item = player.currentItem, item.status != .failed {
            own = true
            syncRemoteCommands()
            if ready { emit("loadedmetadata") }
            emit(isPaused ? "pause" : "play") // so the page's buttons match
            return ["kept": true]
        }
        stopSilenceBridge()
        save(force: true) // the place in the episode being switched away from
        let saved = restore ? Self.saved()[key] : nil
        own = saved != nil
        startAt = Self.safeTime(saved ?? at) // from the page: NaN, ∞ or 1e300 would trap in Int(startAt)
        url = u
        upgraded = u != original
        currentKey = key
        atEnd = false
        ready = false
        resumeAfterReady = false
        artwork = nil; artURL = nil; title = ""; artist = ""
        // a downloaded episode plays from the file; it's still known by its web address
        setItem(Downloads.shared.localFile(for: key) ?? u)
        Downloads.shared.playerReleased()
        syncRemoteCommands()
        updateNowPlaying()
        if let f = SharedStore.artworkFile { try? FileManager.default.removeItem(at: f) } // the last episode's
        publish()
        return ["kept": false, "at": startAt]
    }

    /// Siri, Shortcuts or the widget (Shortcuts.swift): play an episode with no page, from the app's saved place in it
    /// if there is one (as when the page reopens it at launch), else from `e.position`.
    func start(_ e: EpisodeInfo, rate r: Float) {
        // already loaded (by the page, or by an earlier start): just play it
        if e.id == currentKey, let item = player.currentItem, item.status != .failed { return play() }
        guard let u = URL(string: e.url) else { return }
        pinned = nil // this one replaces an earlier one the page hasn't taken up
        _ = load(url: u, key: e.id, gen: Self.nativeGen, at: e.position, rate: r, restore: true)
        pinned = e
        setMeta(title: e.title, artist: e.show, art: e.art)
        play()
    }

    /// Played to the end: Play would start it over.
    var isAtEnd: Bool { atEnd }

    private func setItem(_ source: URL) {
        let item = makeItem(source)
        attachItem(item)
    }

    private func makeItem(_ source: URL) -> AVPlayerItem {
        source.isFileURL
            ? AVPlayerItem(url: source)
            : AVPlayerItem(asset: AVURLAsset(url: OfflineGuard.url(source), options: [AVURLAssetHTTPCookiesKey: [] as [HTTPCookie]]))
    }

    private func attachItem(_ item: AVPlayerItem) {
        itemObservers = [item.observe(\.status, options: [.new]) { [weak self] item, _ in
            Task { @MainActor in self?.itemStatusChanged(item) }
        }]
        let nc = NotificationCenter.default
        if let endObserver { nc.removeObserver(endObserver) }
        if let stallObserver { nc.removeObserver(stallObserver) }
        if let failEndObserver { nc.removeObserver(failEndObserver) }
        endObserver = nc.addObserver(forName: AVPlayerItem.didPlayToEndTimeNotification, object: item, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.ended() }
        }
        stallObserver = nc.addObserver(forName: AVPlayerItem.playbackStalledNotification, object: item, queue: .main) { _ in
            MainActor.assumeIsolated { StreamDoctor.shared.nativeStalled() }
        }
        failEndObserver = nc.addObserver(forName: AVPlayerItem.failedToPlayToEndTimeNotification, object: item, queue: .main) { n in
            let msg = (n.userInfo?[AVPlayerItemFailedToPlayToEndTimeErrorKey] as? Error)?.localizedDescription ?? "failed to play to end"
            MainActor.assumeIsolated { StreamDoctor.shared.nativeItemFailed(msg) }
        }
        player.replaceCurrentItem(with: item)
    }

    func play() {
        guard let item = player.currentItem else { return }
        if isPlayingLocalFile { stopSilenceBridge() }
        cancelFade(restoreVolume: true)
        if webVideoActive { webVideoActive = false }
        syncRemoteCommands()
        if atEnd || (ready && item.duration.seconds.isFinite && player.currentTime().seconds >= item.duration.seconds - 0.5) {
            atEnd = false
            player.seek(to: .zero) // like <audio>: play after the end starts over
        }
        activateSession()
        intent = .playing
        player.defaultRate = rate
        player.playImmediately(atRate: rate)
        StreamDoctor.shared.nativeWillPlay(key: currentKey)
        updateNowPlaying()
    }

    /// Yields remote commands and Now Playing while a web video (YouTube) is playing, so an AirPods tap
    /// doesn't unexpectedly resume a paused podcast underneath it. Does not activate the app process's own
    /// AVAudioSession (WebKit's GPU process manages its own session; activating ours collides with it).
    func setWebVideoActive(_ active: Bool) {
        if active {
            // Never let a late YouTube state message pause or yield while Pocket Handoff owns background audio.
            if StreamDoctor.shared.checkpoint.handoffActive || UIApplication.shared.applicationState == .background {
                StreamDoctor.shared.record("native", "ignored-web-yield (bg/handoffActive)")
                return
            }
            stopSilenceBridge()
            if !isPaused { pause(userInitiated: false) }
            intent = .paused // the web video plays now; nothing native to resume
            webVideoActive = true
            syncRemoteCommands()
            MPNowPlayingInfoCenter.default().nowPlayingInfo = nil
            // Deactivate our app process's AVAudioSession (without notifying other apps) so WebKit.GPU
            // can play YouTube audio immediately without colliding with our .playback session.
            if isPaused {
                try? AVAudioSession.sharedInstance().setActive(false)
            }
        } else if webVideoActive {
            webVideoActive = false
            syncRemoteCommands()
            updateNowPlaying()
        }
    }

    /// Quietly prepares a paired podcast `AVPlayerItem` in a separate standby slot so Pocket Handoff can promote it
    /// on screen lock without clobbering a previously loaded podcast, its `gen`, or the Listening widget.
    func prewarmStandby(url original: URL, key: String, at: Double, rate r: Float, title t: String, artist a: String, art: String?) {
        let u = original.upgradedToHTTPS
        if key == currentKey, let item = player.currentItem, item.status != .failed {
            clearStandby()
            return
        }
        if let existing = standby, existing.key == key, existing.item.status != .failed { return }
        clearStandby()
        let source = Downloads.shared.localFile(for: key) ?? u
        let item = makeItem(source)
        var task: Task<Void, Never>?
        // Warm remote HTTP connection + duration/tracks metadata ahead of lock without activating AVAudioSession.
        if !source.isFileURL, let asset = item.asset as? AVURLAsset {
            task = Task { _ = try? await asset.load(.isPlayable, .duration, .tracks) }
        }
        standby = Standby(key: key, url: u, upgraded: u != original, item: item, rate: r > 0 ? r : 1.0, title: t, artist: a, art: art, prewarmTask: task)
    }

    func clearStandby() {
        if let sb = standby {
            sb.prewarmTask?.cancel()
            (sb.item.asset as? AVURLAsset)?.cancelLoading()
            standby = nil
        }
    }

    /// Called from `willResignActiveNotification` while still foreground-eligible: promotes the standby podcast item
    /// into `AVPlayer` (paused at `volume = 0`, seeking to `at`) and claims `.playback` `AVAudioSession` before iOS
    /// transitions the app to background (preventing `AVAudioSessionErrorCodeCannotStartPlaying`).
    func prepareHandoff(url original: URL, key: String, at: Double, rate r: Float, title t: String, artist a: String, art: String?) {
        cancelFade(restoreVolume: false)
        let target = max(0, at)
        let u = original.upgradedToHTTPS
        let useRate: Float = r > 0 ? r : rate
        rate = useRate
        isVideo = false
        atEnd = false
        if key != currentKey || player.currentItem == nil || player.currentItem?.status == .failed {
            if currentKey != nil { save(force: true) }
            pinned = nil
            handoffOwned = true
            gen = Self.nativeGen
            own = true
            startAt = target
            url = u
            upgraded = u != original
            currentKey = key
            ready = false
            resumeAfterReady = false
            artwork = nil; artURL = nil; title = ""; artist = ""
            if let sb = standby, sb.key == key, sb.item.status != .failed {
                sb.prewarmTask?.cancel()
                standby = nil
                attachItem(sb.item)
                if sb.item.status == .readyToPlay { itemStatusChanged(sb.item) }
            } else {
                clearStandby()
                setItem(Downloads.shared.localFile(for: key) ?? u)
            }
            Downloads.shared.playerReleased()
            setMeta(title: t, artist: a, art: art)
        } else {
            clearStandby()
            handoffOwned = true
            if !t.isEmpty && title.isEmpty { setMeta(title: t, artist: a, art: art) }
            if ready {
                let tol = CMTime(seconds: 0.25, preferredTimescale: 600)
                player.seek(to: CMTime(seconds: target, preferredTimescale: 600), toleranceBefore: tol, toleranceAfter: tol)
            } else {
                startAt = target
            }
        }
        // Claim `.playback` audio session AND start zero-PCM hardware audio IO right now while foreground-eligible
        // so CoreAudio / Bluetooth A2DP + iOS's background audio assertion stay active even if the remote podcast
        // item doesn't reach `.readyToPlay` until after `didEnterBackground` returns.
        ensureSession(video: false)
        startSilenceBridge(timeout: 20)
    }

    /// Starts an in-memory zero-PCM `AVAudioPlayer` loop (exact digital silence) to keep CoreAudio / A2DP alive
    /// while a remote `AVPlayerItem` loads across the lock transition. Always bounded by a hard timeout.
    func startSilenceBridge(timeout: TimeInterval = 20) {
        silenceBridgeWork?.cancel()
        if silenceBridge == nil {
            do {
                let p = try AVAudioPlayer(data: Self.silentWavData, fileTypeHint: AVFileType.wav.rawValue)
                p.numberOfLoops = -1
                p.volume = 1.0 // samples are literal 0x0000 silence; volume=1 prevents CoreAudio from bypassing the render graph
                p.prepareToPlay()
                silenceBridge = p
            } catch {
                StreamDoctor.shared.record("session", "bridge err=\(error.localizedDescription)")
                return
            }
        }
        if silenceBridge?.isPlaying != true {
            _ = silenceBridge?.play()
        }
        let w = DispatchWorkItem { [weak self] in self?.stopSilenceBridge() }
        silenceBridgeWork = w
        DispatchQueue.main.asyncAfter(deadline: .now() + timeout, execute: w)
    }

    func stopSilenceBridge() {
        silenceBridgeWork?.cancel()
        silenceBridgeWork = nil
        if let b = silenceBridge {
            b.stop()
            silenceBridge = nil
        }
    }

    /// Synchronous Pocket Handoff entry point called from `didEnterBackground`: promotes the pre-warmed standby
    /// item (if not already prepared in `willResignActive`), starts `AVPlayer` IMMEDIATELY at `volume = 0` so iOS
    /// sees active background audio before `didEnterBackground` returns, seeks to `at`, and ramps volume `0 → 1`.
    func handoffPlay(url original: URL, key: String, at: Double, rate r: Float, title t: String, artist a: String, art: String?, fadeIn: TimeInterval) {
        cancelFade(restoreVolume: false)
        let target = max(0, at)
        let u = original.upgradedToHTTPS
        let useRate: Float = r > 0 ? r : rate
        rate = useRate
        webVideoActive = false
        atEnd = false
        isVideo = false
        pendingFadeIn = fadeIn
        intent = .playing

        if key != currentKey || player.currentItem == nil || player.currentItem?.status == .failed {
            if currentKey != nil { save(force: true) }
            pinned = nil
            handoffOwned = true
            gen = Self.nativeGen
            own = true
            startAt = target
            url = u
            upgraded = u != original
            currentKey = key
            ready = false
            resumeAfterReady = true
            artwork = nil; artURL = nil; title = ""; artist = ""
            if let sb = standby, sb.key == key, sb.item.status != .failed {
                sb.prewarmTask?.cancel()
                standby = nil
                attachItem(sb.item)
                if sb.item.status == .readyToPlay { itemStatusChanged(sb.item) }
            } else {
                clearStandby()
                setItem(Downloads.shared.localFile(for: key) ?? u)
            }
            Downloads.shared.playerReleased()
            setMeta(title: t, artist: a, art: art)
        } else {
            clearStandby()
            handoffOwned = true
            if !t.isEmpty && title.isEmpty { setMeta(title: t, artist: a, art: art) }
            if ready {
                resumeAfterReady = false
                syncRemoteCommands()
                activateSession()
                player.defaultRate = useRate
                player.volume = fadeIn > 0 ? 0.0 : 1.0
                // Start playing synchronously BEFORE seeking so iOS immediately sees active background audio!
                let curPos = player.currentTime().seconds
                let needsSeek = !(curPos.isFinite && abs(curPos - target) <= 1.25)
                if needsSeek && !isPlayingLocalFile { startSilenceBridge(timeout: 20) }
                player.playImmediately(atRate: useRate)
                if !needsSeek {
                    StreamDoctor.shared.record("native", "handoff-immediate t=\(Int(curPos))s")
                    if fadeIn > 0 { rampVolume(from: 0.0, to: 1.0, duration: fadeIn) } else { player.volume = 1.0 }
                } else {
                    let token = fadeToken
                    let tol = CMTime(seconds: 0.25, preferredTimescale: 600)
                    player.seek(to: CMTime(seconds: target, preferredTimescale: 600), toleranceBefore: tol, toleranceAfter: tol) { [weak self] _ in
                        Task { @MainActor in
                            guard let self, !self.webVideoActive, self.fadeToken == token else { return }
                            StreamDoctor.shared.record("native", "handoff-seek-done t=\(Int(self.position))s status=\(self.player.timeControlStatus.rawValue)")
                            if self.player.timeControlStatus == .paused { self.player.playImmediately(atRate: self.rate) }
                            if fadeIn > 0 { self.rampVolume(from: 0.0, to: 1.0, duration: fadeIn) } else { self.player.volume = 1.0 }
                            self.updateNowPlaying()
                        }
                    }
                }
                updateNowPlaying()
                publish()
                return
            } else {
                startAt = target
                resumeAfterReady = true
            }
        }
        syncRemoteCommands()
        activateSession()
        startSilenceBridge(timeout: 20)
        player.defaultRate = useRate
        player.volume = fadeIn > 0 ? 0.0 : 1.0
        player.playImmediately(atRate: useRate)
        updateNowPlaying()
        publish()
    }

    /// Smoothly fades out the podcast and yields remote commands back to YouTube on foreground return.
    func handoffFadeOutAndYield(duration: TimeInterval) {
        let startVol = player.volume
        guard !isPaused, duration > 0, startVol > 0.01 else {
            cancelFade(restoreVolume: true)
            setWebVideoActive(true)
            return
        }
        rampVolume(from: startVol, to: 0.0, duration: duration) { [weak self] in
            guard let self else { return }
            self.pause(userInitiated: false)
            self.player.volume = 1.0
            self.setWebVideoActive(true)
        }
    }

    // MARK: StreamDoctor recovery hooks

    func resumeFromDoctor() {
        guard !webVideoActive, player.currentItem != nil else { return }
        play()
    }

    func doctorNudge() {
        guard !webVideoActive, player.currentItem != nil else { return }
        cancelFade(restoreVolume: true)
        activateSession()
        let cur = position
        if ready {
            player.seek(to: CMTime(seconds: max(0, cur), preferredTimescale: 600), toleranceBefore: .zero, toleranceAfter: .zero) { [weak self] _ in
                Task { @MainActor in
                    guard let self, !self.webVideoActive else { return }
                    self.player.playImmediately(atRate: self.rate)
                }
            }
        } else {
            player.playImmediately(atRate: rate)
        }
    }

    func doctorRebuild() {
        guard !webVideoActive, let url, let key = currentKey else { return }
        cancelFade(restoreVolume: true)
        let cur = position
        startAt = max(0, cur)
        ready = false
        resumeAfterReady = true
        setItem(Downloads.shared.localFile(for: key) ?? url)
        activateSession()
        player.defaultRate = rate
        player.playImmediately(atRate: rate)
    }

    func handleMediaServicesReset(shouldResume: Bool) {
        stopSilenceBridge()
        if !webVideoActive && url != nil {
            activateSession()
            syncRemoteCommands()
            updateNowPlaying()
            if shouldResume { doctorRebuild() }
        } else if webVideoActive {
            ensureSession(video: true)
        }
    }

    func pause(userInitiated: Bool = true) {
        stopSilenceBridge()
        resumeAfterReady = false
        cancelFade(restoreVolume: true)
        intent = .paused
        player.pause()
        save(force: true)
        StreamDoctor.shared.nativePaused(userInitiated: userInitiated, key: currentKey)
        updateNowPlaying()
        if lastPaused { emit("pause") }
    }

    /// What an AirPods stem click does.
    func toggle() {
        if isPaused { play() } else { pause() }
    }

    func seek(to t: Double) {
        guard player.currentItem != nil else { return }
        atEnd = false
        if !ready { startAt = Self.safeTime(t); return }
        player.seek(to: CMTime(seconds: Self.safeTime(t), preferredTimescale: 600), toleranceBefore: .zero, toleranceAfter: .zero) { [weak self] _ in
            Task { @MainActor in
                self?.save(force: true)
                self?.updateNowPlaying()
                self?.emit("timeupdate")
            }
        }
    }

    func setRate(_ r: Float) {
        rate = r
        player.defaultRate = r
        if player.timeControlStatus != .paused { player.rate = r }
        updateNowPlaying()
    }

    func setMeta(title t: String, artist a: String, art: String?) {
        title = t; artist = a
        updateNowPlaying()
        publish()
        guard let art, let rawArt = URL(string: art), rawArt.isWebURL, art != self.artURL else { return }
        let artURL = rawArt.upgradedToHTTPS
        self.artURL = art
        Task {
            var req = URLRequest(url: artURL, timeoutInterval: 15)
            req.httpShouldHandleCookies = false
            guard let (data, _) = try? await NativeFetch.mediaSession.limitedData(for: req, max: 10_000_000, delegate: UpgradeRedirects.shared, check: { r in
                      guard (200..<300).contains((r as? HTTPURLResponse)?.statusCode ?? 0) else { throw NativeFetch.FetchError("No artwork") }
                  }),
                  // the Lock Screen and Control Center show it a few hundred points across: a ~600 px copy, not the whole picture
                  let image = await Task.detached(priority: .utility, operation: { Self.artworkImage(data, maxPixels: 600) }).value else { return }
            // a small copy for the Listening widget, which can't load pictures itself
            let side = max(image.size.width, image.size.height), scale = min(1, 300 / max(side, 1))
            let thumb = await image.byPreparingThumbnail(ofSize: CGSize(width: image.size.width * scale, height: image.size.height * scale))
            await MainActor.run {
                guard self.artURL == art else { return }
                self.artwork = MPMediaItemArtwork(boundsSize: image.size) { _ in image }
                self.updateNowPlaying()
                if let file = SharedStore.artworkFile, let jpeg = thumb?.jpegData(compressionQuality: 0.8) {
                    try? FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
                    if (try? jpeg.write(to: file, options: .atomic)) != nil { Shortcuts.reloadWidgets(WidgetKind.listening) }
                }
            }
        }
    }

    /// Sleep timer: pause after `secs` (0 cancels). The page has its own, but it's frozen while the phone is locked.
    func sleep(after secs: Double) {
        sleepWork?.cancel(); sleepWork = nil
        guard secs > 0 else { return }
        let w = DispatchWorkItem { [weak self] in self?.sleepWork = nil; self?.pause() }
        sleepWork = w
        DispatchQueue.main.asyncAfter(deadline: .now() + secs, execute: w)
    }

    /// At the end AVPlayer still reports "playing" for a moment; the page must hear paused.
    var isPaused: Bool { atEnd || player.timeControlStatus == .paused }

    /// Current playback position in seconds (used by StreamDoctor for handoff and stall checks).
    var currentPosition: Double { position }

    /// True when the active native item is backed by a local downloaded file.
    var isPlayingLocalFile: Bool { (player.currentItem?.asset as? AVURLAsset)?.url.isFileURL ?? false }

    /// Compact AVPlayer diagnostics for Flight Recorder logs (status, waiting reason, buffer state, volume, silence bridge).
    var debugSummary: String {
        let st = player.timeControlStatus.rawValue
        let rsn: String
        switch player.reasonForWaitingToPlay {
        case .toMinimizeStalls: rsn = "minStalls"
        case .noItemToPlay: rsn = "noItem"
        case .evaluatingBufferingRate: rsn = "evalBuf"
        case .interstitialEvent: rsn = "interstitial"
        case nil: rsn = "none"
        default: rsn = player.reasonForWaitingToPlay?.rawValue ?? "?"
        }
        var lku = "-", be = "-", bufStr = "0s"
        if let item = player.currentItem {
            lku = item.isPlaybackLikelyToKeepUp ? "1" : "0"
            be = item.isPlaybackBufferEmpty ? "1" : "0"
            let cur = player.currentTime().seconds
            if cur.isFinite {
                let ranges = item.loadedTimeRanges.map(\.timeRangeValue)
                let match = ranges.first { r in
                    let s = r.start.seconds, e = (r.start + r.duration).seconds
                    return s.isFinite && e.isFinite && cur >= s - 0.5 && cur <= e
                } ?? ranges.last { ($0.start + $0.duration).seconds >= cur }
                if let r = match {
                    let end = (r.start + r.duration).seconds
                    if end.isFinite { bufStr = "\(Int(min(999_999, max(0, end - cur))))s" }
                }
            }
        }
        let br = silenceBridge?.isPlaying == true ? 1 : 0
        return "st=\(st) rsn=\(rsn) lku=\(lku) be=\(be) buf=\(bufStr) r=\(String(format: "%.1f", player.rate)) v=\(String(format: "%.2f", player.volume)) br=\(br)"
    }

    /// Where playback is, or where it will start before the episode is ready.
    private var position: Double {
        let t = player.currentTime().seconds
        return ready && t.isFinite ? t : startAt
    }

    func unload() {
        stopSilenceBridge()
        sleepWork?.cancel(); sleepWork = nil
        cancelFade(restoreVolume: true)
        player.pause()
        if let currentKey { var s = Self.savedEntries(); s[currentKey] = nil; UserDefaults.standard.set(s, forKey: Self.savedKey) }
        let nc = NotificationCenter.default
        if let endObserver { nc.removeObserver(endObserver); self.endObserver = nil }
        if let stallObserver { nc.removeObserver(stallObserver); self.stallObserver = nil }
        if let failEndObserver { nc.removeObserver(failEndObserver); self.failEndObserver = nil }
        player.replaceCurrentItem(with: nil)
        clearStandby()
        handoffOwned = false
        url = nil; currentKey = nil; ready = false; pinned = nil; isVideo = false; resumeAfterReady = false; pendingFadeIn = 0
        intent = .paused
        Downloads.shared.playerReleased()
        syncRemoteCommands()
        StreamDoctor.shared.nativeUnloaded()
        publish() // closed: the widget offers the newest episode instead
        MPNowPlayingInfoCenter.default().nowPlayingInfo = nil
        if !webVideoActive {
            try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
        }
    }

    var isNativeGen: Bool { gen == Self.nativeGen }
    var isHandoffOwned: Bool { handoffOwned }
    /// A web video (YouTube) has the audio: remote commands and Now Playing are its.
    var isYieldedToWeb: Bool { webVideoActive }

    func currentEpisodeInfo() -> EpisodeInfo? {
        guard let key = currentKey, let url else { return nil }
        let d = player.currentItem?.duration.seconds ?? 0
        return EpisodeInfo(id: key, title: title, show: artist, url: url.absoluteString,
                           art: artURL, position: position, duration: d.isFinite && d > 0 ? d : 0)
    }

    func state() -> [String: Any] {
        var s: [String: Any] = ["url": url?.absoluteString ?? "", "gen": gen, "own": own,
                                "paused": isPaused, "rate": rate, "video": isVideo,
                                "key": currentKey ?? "", "title": title, "artist": artist,
                                "art": artURL ?? "", "handoffOwned": handoffOwned,
                                "pinned": pinned?.id ?? ""]
        s["t"] = position
        s["local"] = (player.currentItem?.asset as? AVURLAsset)?.url.isFileURL ?? false // playing a download
        if let d = player.currentItem?.duration.seconds, d.isFinite, d > 0 { s["d"] = d }
        return s
    }

    // MARK: player events

    private func itemStatusChanged(_ item: AVPlayerItem) {
        guard item == player.currentItem else { return }
        switch item.status {
        case .readyToPlay where !ready:
            ready = true
            let shouldResume = resumeAfterReady
            let fade = pendingFadeIn
            resumeAfterReady = false
            pendingFadeIn = 0
            if startAt > 1 {
                StreamDoctor.shared.record("native", "ready startAt=\(Int(startAt))s resume=\(shouldResume) local=\(isPlayingLocalFile) \(debugSummary)")
                let token = fadeToken
                let tol = shouldResume ? CMTime(seconds: 1, preferredTimescale: 600) : .zero
                player.seek(to: CMTime(seconds: startAt, preferredTimescale: 600), toleranceBefore: tol, toleranceAfter: tol) { [weak self] _ in
                    Task { @MainActor in
                        guard let self else { return }
                        if shouldResume && !self.webVideoActive && self.fadeToken == token {
                            self.activateSession()
                            self.player.defaultRate = self.rate
                            self.player.playImmediately(atRate: self.rate)
                            if fade > 0 { self.rampVolume(from: 0.0, to: 1.0, duration: fade) } else { self.player.volume = 1.0 }
                            StreamDoctor.shared.record("native", "seek-done t=\(Int(self.position))s fade=\(fade > 0) \(self.debugSummary)")
                        }
                        self.emit("loadedmetadata"); self.updateNowPlaying()
                    }
                }
            } else {
                if shouldResume && !webVideoActive {
                    activateSession()
                    player.defaultRate = rate
                    player.playImmediately(atRate: rate)
                    if fade > 0 { rampVolume(from: 0.0, to: 1.0, duration: fade) } else { player.volume = 1.0 }
                }
                StreamDoctor.shared.record("native", "ready startAt=\(Int(startAt))s resume=\(shouldResume) local=\(isPlayingLocalFile) \(debugSummary)")
                emit("loadedmetadata"); updateNowPlaying()
            }
        case .failed:
            NSLog("FeedMe audio: failed %@", item.error?.localizedDescription ?? "?")
            // a download that won't open: stream it instead of giving up
            if (item.asset as? AVURLAsset)?.url.isFileURL == true, let url, !ready {
                let resume = player.rate > 0 || player.timeControlStatus == .waitingToPlayAtSpecifiedRate
                setItem(url)
                if resume { player.playImmediately(atRate: rate) }
                return
            }
            stopSilenceBridge()
            StreamDoctor.shared.nativeItemFailed(item.error?.localizedDescription ?? "failed")
            // the page can say why: an http-only site needs saying, a generic failure doesn't
            emit("error", ["error": HTTPSOnly.message(for: item.error, upgraded: upgraded) ?? ""])
        default: break
        }
    }

    private func playStateChanged() {
        let paused = isPaused
        guard paused != lastPaused else { return }
        lastPaused = paused
        if paused { save(force: true) }
        updateNowPlaying()
        publish()
        emit(paused ? "pause" : "play")
        // Remote play (AirPods, Lock Screen, Siri) of an episode the app started: show it in the page. Not for Pocket
        // Handoff audio, which the foreground handoff payload aligns (a restore:false load here would clear handoffOwned).
        if !paused, gen == Self.nativeGen, !handoffOwned, let ep = currentEpisodeInfo() {
            Podcasts.showInPage(ep)
        }
    }

    /// The player's rate changed. `.setRateCalled` is someone pressing play or pause: AudioEngine's own calls have set
    /// `intent` already, so a change that disagrees with it came from AVKit's or Picture in Picture's buttons, which
    /// drive the shared AVPlayer directly (#42). Any other reason (an interruption, the app going to the background, a
    /// start that failed) is the system's, and leaves the intent alone so recovery resumes.
    private func rateChanged(reason: String?) {
        guard player.currentItem != nil, !atEnd else { return }
        let running = player.rate > 0
        guard reason == AVPlayer.RateDidChangeReason.setRateCalled.rawValue else {
            if !running, intent == .playing {
                StreamDoctor.shared.record("native", "rate=0 reason=\(Self.reasonName(reason)) (system: intent stays playing)")
            }
            return
        }
        if running, intent == .paused, !webVideoActive {
            intent = .playing
            StreamDoctor.shared.nativeWillPlay(key: currentKey, external: true) // re-arms the watchdog
        } else if !running, intent == .playing {
            // Checked a moment later, and only if the pause still stands: iOS pauses the player itself at the end of an
            // episode (ended()) and for some route changes (StreamDoctor.onRouteChange decides those).
            let key = currentKey
            extPauseCheck?.cancel()
            extPauseCheck = Task { @MainActor [weak self] in
                try? await Task.sleep(for: .milliseconds(600))
                guard let self, !Task.isCancelled, self.currentKey == key, self.intent == .playing, self.isPaused,
                      !self.atEnd, !self.webVideoActive, self.player.currentItem?.status != .failed,
                      !StreamDoctor.shared.isInterrupted,
                      Date().timeIntervalSince(StreamDoctor.shared.lastRouteChangeAt) > 2 else { return }
                self.intent = .paused
                self.save(force: true)
                StreamDoctor.shared.nativePaused(userInitiated: true, key: key, external: true)
            }
        }
    }

    private static func reasonName(_ r: String?) -> String {
        switch r {
        case AVPlayer.RateDidChangeReason.setRateCalled.rawValue: return "setRate"
        case AVPlayer.RateDidChangeReason.setRateFailed.rawValue: return "setRateFailed"
        case AVPlayer.RateDidChangeReason.audioSessionInterrupted.rawValue: return "interrupted"
        case AVPlayer.RateDidChangeReason.appBackgrounded.rawValue: return "appBackgrounded"
        default: return r ?? "?"
        }
    }

    private func tick() {
        guard ready, player.timeControlStatus != .paused else { return }
        save()
        let playing = player.timeControlStatus == .playing && player.reasonForWaitingToPlay == nil && player.rate > 0
        StreamDoctor.shared.nativeProgress(time: position, waitingReason: player.reasonForWaitingToPlay, isActuallyPlaying: playing)
        // only while the page can hear it: calls queued to a suspended page would pile up for the whole episode
        if UIApplication.shared.applicationState == .active { emit("timeupdate") }
    }

    private func ended() {
        stopSilenceBridge()
        // <audio> order: pause, then ended (the page saves the position on pause, then marks the episode played)
        atEnd = true
        intent = .paused
        if !lastPaused { lastPaused = true; emit("pause") }
        if let currentKey { var s = Self.savedEntries(); s[currentKey] = nil; UserDefaults.standard.set(s, forKey: Self.savedKey) }
        StreamDoctor.shared.nativeEnded()
        updateNowPlaying()
        publish()
        emit("ended")
    }

    /// Back from the background: the page was frozen, so tell it where things stand now.
    @objc private func foreground() {
        guard url != nil else { return }
        emit("timeupdate")
        emit(isPaused ? "pause" : "play")
    }

    private func emit(_ type: String, _ extra: [String: Any] = [:]) { onEvent?(type, state().merging(extra) { a, _ in a }) }

    // MARK: lock screen and remote commands

    private func setUpRemoteCommands() {
        let c = MPRemoteCommandCenter.shared()
        c.playCommand.addTarget { [weak self] _ in
            StreamDoctor.shared.record("remote", "play")
            self?.play(); return .success
        }
        c.pauseCommand.addTarget { [weak self] _ in
            StreamDoctor.shared.record("remote", "pause")
            self?.pause(userInitiated: true); return .success
        }
        c.togglePlayPauseCommand.addTarget { [weak self] _ in
            StreamDoctor.shared.record("remote", "toggle (wasPaused=\(self?.isPaused ?? true))")
            self?.toggle(); return .success
        } // AirPods
        c.skipBackwardCommand.preferredIntervals = [15]
        c.skipBackwardCommand.addTarget { [weak self] e in
            guard let self else { return .commandFailed }
            let d = (e as? MPSkipIntervalCommandEvent)?.interval ?? 15
            StreamDoctor.shared.record("remote", "skip -\(Int(d))s")
            self.seek(to: max(0, self.position - d)); return .success
        }
        c.skipForwardCommand.preferredIntervals = [30]
        c.skipForwardCommand.addTarget { [weak self] e in
            guard let self else { return .commandFailed }
            let d = (e as? MPSkipIntervalCommandEvent)?.interval ?? 30
            StreamDoctor.shared.record("remote", "skip +\(Int(d))s")
            var t = self.position + d
            if let dur = self.player.currentItem?.duration.seconds, dur.isFinite { t = min(t, dur - 1) }
            self.seek(to: t); return .success
        }
        c.changePlaybackPositionCommand.addTarget { [weak self] e in
            guard let self, let e = e as? MPChangePlaybackPositionCommandEvent else { return .commandFailed }
            StreamDoctor.shared.record("remote", "scrub \(Int(e.positionTime))s")
            self.seek(to: e.positionTime); return .success
        }
        c.nextTrackCommand.isEnabled = false
        c.previousTrackCommand.isEnabled = false
    }

    private func syncRemoteCommands() {
        setRemoteCommandsEnabled(url != nil && !webVideoActive)
    }

    private func setRemoteCommandsEnabled(_ on: Bool) {
        let c = MPRemoteCommandCenter.shared()
        c.playCommand.isEnabled = on
        c.pauseCommand.isEnabled = on
        c.togglePlayPauseCommand.isEnabled = on
        c.skipBackwardCommand.isEnabled = on
        c.skipForwardCommand.isEnabled = on
        c.changePlaybackPositionCommand.isEnabled = on
    }

    private func updateNowPlaying() {
        guard url != nil, !webVideoActive else { MPNowPlayingInfoCenter.default().nowPlayingInfo = nil; return }
        let s = state()
        var info: [String: Any] = [
            MPMediaItemPropertyTitle: title.isEmpty ? "Feed Me" : title,
            MPMediaItemPropertyArtist: artist,
            MPMediaItemPropertyAlbumTitle: artist,
            MPNowPlayingInfoPropertyElapsedPlaybackTime: s["t"] as? Double ?? 0,
            MPNowPlayingInfoPropertyPlaybackRate: isPaused ? 0.0 : Double(rate),
            MPNowPlayingInfoPropertyDefaultPlaybackRate: Double(rate),
            MPNowPlayingInfoPropertyMediaType: (isVideo ? MPNowPlayingInfoMediaType.video : MPNowPlayingInfoMediaType.audio).rawValue,
        ]
        if let d = s["d"] as? Double { info[MPMediaItemPropertyPlaybackDuration] = d }
        if let artwork { info[MPMediaItemPropertyArtwork] = artwork }
        MPNowPlayingInfoCenter.default().nowPlayingInfo = info
    }

    private func activateSession() {
        ensureSession(video: isVideo)
    }

    private func ensureSession(video: Bool) {
        let s = AVAudioSession.sharedInstance()
        do {
            try s.setCategory(.playback, mode: video ? .moviePlayback : .spokenAudio)
        } catch {
            StreamDoctor.shared.record("session", "setCategory err=\((error as NSError).code) \(error.localizedDescription)")
        }
        do {
            try s.setActive(true)
        } catch {
            StreamDoctor.shared.record("session", "setActive err=\((error as NSError).code) \(error.localizedDescription)")
        }
    }

    private func cancelFade(restoreVolume: Bool) {
        fadeToken += 1
        fadeTimer?.invalidate()
        fadeTimer = nil
        pendingFadeIn = 0
        if restoreVolume { player.volume = 1.0 }
    }

    private func rampVolume(from start: Float, to end: Float, duration: TimeInterval, done: (() -> Void)? = nil) {
        cancelFade(restoreVolume: false)
        let myToken = fadeToken
        let steps = max(1, Int((duration / 0.025).rounded()))
        var step = 0
        player.volume = start
        let t = Timer.scheduledTimer(withTimeInterval: duration / Double(steps), repeats: true) { [weak self] timer in
            MainActor.assumeIsolated {
                guard let self, self.fadeToken == myToken, self.fadeTimer === timer else {
                    timer.invalidate()
                    return
                }
                step += 1
                let frac = min(1.0, Float(step) / Float(steps))
                self.player.volume = start + (end - start) * frac
                if step >= steps {
                    timer.invalidate()
                    self.fadeTimer = nil
                    done?()
                }
            }
        }
        RunLoop.main.add(t, forMode: .common)
        fadeTimer = t
    }

    // MARK: positions

    /// Saved places, newest kept: key → [position, when saved (seconds since 1970)]. An older version kept key → position;
    /// those still load (as saved long ago, so they're the first to go).
    static func saved() -> [String: Double] { savedEntries().mapValues { $0[0] } }

    private static func savedEntries() -> [String: [Double]] {
        let raw = UserDefaults.standard.dictionary(forKey: savedKey) ?? [:]
        return raw.compactMapValues { v in
            if let a = v as? [Double], let t = a.first, t.isFinite { return [t, a.count > 1 ? a[1] : 0] }
            if let t = (v as? NSNumber)?.doubleValue, t.isFinite { return [t, 0] } // the older format
            return nil
        }
    }

    /// At most `keep` places: the oldest saved go first.
    static func trimmed(_ s: [String: [Double]], keep: Int = 40) -> [String: [Double]] {
        guard s.count > keep else { return s }
        return Dictionary(uniqueKeysWithValues: s.sorted { ($0.value.last ?? 0) > ($1.value.last ?? 0) }.prefix(keep).map { ($0.key, $0.value) })
    }

    /// A time from the page, made safe for CMTime and Int(_:) (which traps on NaN, ∞ and numbers too large for an Int).
    nonisolated static func safeTime(_ t: Double) -> Double { t.isFinite ? min(max(0, t), 1e9) : 0 }

    /// A picture decoded straight to at most `maxPixels` on its long side (a full decode of a large one takes a lot of memory).
    nonisolated static func artworkImage(_ data: Data, maxPixels: Int) -> UIImage? {
        guard let src = CGImageSourceCreateWithData(data as CFData, nil), CGImageSourceGetCount(src) > 0,
              let cg = CGImageSourceCreateThumbnailAtIndex(src, 0, [
                  kCGImageSourceCreateThumbnailFromImageAlways: true,
                  kCGImageSourceCreateThumbnailWithTransform: true,
                  kCGImageSourceThumbnailMaxPixelSize: maxPixels,
              ] as CFDictionary) else { return nil }
        return UIImage(cgImage: cg)
    }

    private func save(force: Bool = false) {
        guard ready, !atEnd, let currentKey, force || Date().timeIntervalSince(lastSave) > 5 else { return }
        let t = player.currentTime().seconds
        guard t.isFinite else { return }
        lastSave = Date()
        var s = Self.savedEntries()
        s[currentKey] = [t, lastSave.timeIntervalSince1970]
        if s.count > 50 { s = Self.trimmed(s) }
        UserDefaults.standard.set(s, forKey: Self.savedKey)
        publish(reload: false) // the place only: no widget reload every few seconds
    }

    /// What Siri, Shortcuts and the Listening widget know of the player (SharedStore), kept after the app quits.
    private func publish(reload: Bool = true) {
        var snap: PlayerSnapshot?
        if let currentKey, let url {
            let d = player.currentItem?.duration.seconds ?? 0
            snap = PlayerSnapshot(episode: EpisodeInfo(id: currentKey, title: title, show: artist, url: url.absoluteString, art: artURL,
                                                       position: position, duration: d.isFinite ? d : 0),
                                  playing: !isPaused, finished: atEnd, rate: Double(rate))
        }
        // when it last played (the Listening widget turns to the shows two hours later): now while it plays or as it
        // stops; once paused, the moment it paused
        let old = SharedStore.read(PlayerSnapshot.self, SharedStore.playerKey)
        if var s = snap {
            let kept = !s.playing && old?.playing == false && old?.episode.id == s.episode.id ? old?.updated : nil
            s.updated = kept ?? Date()
            snap = s
        }
        let shown = snap?.sameShown(old) ?? (old == nil)
        // `reload: false` skips the reload for a new place only. Anything else the widget shows (playing or paused, the
        // episode) reloads it even then: pause() saves first, and the publish after it then found nothing new, so the
        // Listening widget went on showing "Playing" (#45)
        var placeOnly = snap
        if let o = old?.episode, placeOnly?.episode.id == o.id { placeOnly?.episode.position = o.position; placeOnly?.episode.duration = o.duration }
        let onlyPlaceChanged = placeOnly?.sameShown(old) ?? (old == nil)
        if SharedStore.write(snap, SharedStore.playerKey), !shown, reload || !onlyPlaceChanged {
            #if DEBUG
            widgetReloads += 1
            #endif
            Shortcuts.reloadWidgets(WidgetKind.listening)
        }
    }
}

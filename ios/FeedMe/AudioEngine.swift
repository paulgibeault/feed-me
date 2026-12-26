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

/// Who holds the app's audio session. WebKit plays web video (YouTube) in its own GPU process, with its own session:
/// when it starts, ours gets an interruption that began and never ends. That is `webKit`, not an interruption to wait
/// out: nothing of ours was playing, or we were giving the audio to the video anyway.
enum SessionHolder: String {
    case app        // ours, or free
    case webKit     // WebKit took it for a web video
    case interrupted // a call, Siri, an alarm: wait for the end, then maybe resume
}

/// Plays podcast episodes natively so AirPods, the lock screen and Control Center keep working after a pause.
/// A web page can't do this on iOS: the system freezes it a few seconds after its audio stops.
///
/// The page drives it through the bridge (`audio.*`) and hears back through `onEvent`, which carries the same
/// event names as an `<audio>` element (loadedmetadata, timeupdate, play, pause, ended, error).
///
/// It also owns the audio session: interruptions, route changes and a media-services reset are handled here
/// (`onInterruption`, `onRouteChange`, `onMediaServicesReset`). Pocket Handoff (PocketHandoff.swift) drives the
/// handoff calls (`warmUpHandoff`, `startHandoff`, `cancelHandoff`, `endHandoffToVideo`, `finishHandoff`).
@MainActor
final class AudioEngine: NSObject {
    static let shared = AudioEngine()

    /// (type, state) → the page. State: url, t (seconds), d (duration), paused, rate, video.
    var onEvent: ((String, [String: Any]) -> Void)?
    /// A new `AVPlayer` replaced the old one (after a media-services reset): AVKit's view has to show the new one.
    var onPlayerReplaced: ((AVPlayer) -> Void)?

    private var player = AVPlayer()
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
    private var timeObserver: Any?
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

    // MARK: the audio session
    private(set) var session: SessionHolder = .app
    /// A call or Siri has the audio (see SessionHolder): the watchdog leaves the player alone.
    var isInterrupted: Bool { session == .interrupted }
    /// When the audio route last changed; iOS pauses the player for some route changes, which aren't the listener's.
    private(set) var lastRouteChangeAt = Date.distantPast
    private var lastRoute = ""
    private var sessionObservers: [NSObjectProtocol] = []

    // MARK: Pocket Handoff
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
    /// What the player held before a handoff took it (the page's mini-player episode), put back when the handoff is
    /// cancelled (Control Center, a call banner: a resign that wasn't a lock) or ends with the video playing again.
    /// No AVFoundation objects: the episode is opened again from its address, at its place.
    private struct Previous {
        let key: String?
        let url: URL?
        let upgraded: Bool
        let gen: Int
        let position: Double
        let rate: Float
        let isVideo: Bool
        let atEnd: Bool
        let title: String
        let artist: String
        let artURL: String?
        let artwork: MPMediaItemArtwork?
        let pinned: EpisodeInfo?
    }
    private var previous: Previous?
    /// A handoff is prepared (resign) but not confirmed (background): the paired episode plays at volume 0. This
    /// replaces the old digital-silence bridge (#45): the real episode keeps the audio hardware and the app's background
    /// audio going across the lock. Not the listener's intent: no Now Playing, no widget, no remote commands, no watchdog.
    private(set) var warming = false
    /// When the current handoff started playing (a WebKit interruption right after it is reclaimed once).
    private var handoffStartedAt: Date?
    private var handoffReclaimed = false
    /// Called once when the handoff episode first renders audio (PocketHandoff ends its background task then).
    private var onRendering: (() -> Void)?
    /// Fading out to give the audio back to the video: a WebKit interruption now is the video starting.
    private var yieldingToWeb = false
    /// True while a Pocket Handoff episode owns the native player (prevents a `restore: true` load after a
    /// WebContent process reload from replacing the playing handoff podcast with an older mini-player episode).
    private var handoffOwned = false
    /// An episode Siri, Shortcuts or the widget started (`start`) that the page hasn't taken up yet. Until it does, the
    /// player's events carry `nativeGen`, a number the page never uses, so the page ignores them (it still has its own
    /// episode loaded, and would otherwise save this one's place, or mark it played, under that one).
    private var pinned: EpisodeInfo?
    private static let nativeGen = -1

    struct QueuedItem: Sendable, Equatable {
        let id: String
        let url: URL
        let title: String
        let show: String
        let art: String?
        let at: Double
        let rate: Float
        let video: Bool
        let ytArticleId: String?
        let ytVideoId: String?
        let syncOffset: Double
    }

    private(set) var queue: [QueuedItem] = []
    private(set) var autoplayQueue: Bool = true
    private(set) var sleepAtEnd: Bool = false
    private(set) var remoteNextEnabled: Bool = false
    private(set) var finishedKeys: [String] = []

    private static let savedKey = "feedme.audio.saved" // [url: position], survives the app being killed
    private static let finishedKey = "feedme.audio.finished" // latest finished episode IDs awaiting page ack
    private static let finishedLimit = 200
    #if DEBUG
    private(set) var widgetReloads = 0 // the Listening widget reloads publish() asked for (SelfTest)
    #endif

    private override init() {
        super.init()
        var loadedFinished: [String] = []
        for id in UserDefaults.standard.stringArray(forKey: Self.finishedKey) ?? [] where !id.isEmpty {
            loadedFinished.removeAll { $0 == id }
            loadedFinished.append(id)
        }
        if loadedFinished.count > Self.finishedLimit {
            loadedFinished.removeFirst(loadedFinished.count - Self.finishedLimit)
        }
        finishedKeys = loadedFinished
        observe(player)
        setUpRemoteCommands()
        setRemoteCommandsEnabled(false) // claimed only while a native episode is loaded and not yielded to web video
        let nc = NotificationCenter.default
        nc.addObserver(self, selector: #selector(foreground), name: UIApplication.willEnterForegroundNotification, object: nil)
        lastRoute = Self.routeSummary()
        // on the main queue, so @MainActor state is never touched off-main
        sessionObservers = [
            nc.addObserver(forName: AVAudioSession.interruptionNotification, object: nil, queue: .main) { [weak self] n in
                let info = Self.interruptionInfo(n)
                MainActor.assumeIsolated { self?.onInterruption(info) }
            },
            nc.addObserver(forName: AVAudioSession.routeChangeNotification, object: nil, queue: .main) { [weak self] n in
                let raw = n.userInfo?[AVAudioSessionRouteChangeReasonKey] as? UInt ?? 0
                MainActor.assumeIsolated { self?.onRouteChange(AVAudioSession.RouteChangeReason(rawValue: raw)) }
            },
            nc.addObserver(forName: AVAudioSession.mediaServicesWereResetNotification, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.onMediaServicesReset() }
            },
        ]
    }

    /// The player's observers: play state, the half-second tick, and the rate-change reason.
    private func observe(_ p: AVPlayer) {
        p.automaticallyWaitsToMinimizeStalling = true
        statusObserver = p.observe(\.timeControlStatus, options: [.new]) { [weak self] _, _ in
            Task { @MainActor in self?.playStateChanged() }
        }
        timeObserver = p.addPeriodicTimeObserver(forInterval: CMTime(seconds: 0.5, preferredTimescale: 600), queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.tick() }
        }
        if let rateObserver { NotificationCenter.default.removeObserver(rateObserver) }
        rateObserver = NotificationCenter.default.addObserver(forName: AVPlayer.rateDidChangeNotification, object: p, queue: .main) { [weak self] n in
            let reason = (n.userInfo?[AVPlayer.rateDidChangeReasonKey] as? AVPlayer.RateDidChangeReason)?.rawValue
            MainActor.assumeIsolated { self?.rateChanged(reason: reason) }
        }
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
        // payload (AppLifecycle.pendingForegroundPayload) aligns the page; once it has ended, nothing else will,
        // so tell the page which episode the app holds, or its mini player would show one episode and play another.
        if restore, handoffOwned, key != currentKey, player.currentItem != nil {
            if !PocketHandoff.shared.isActive, let ep = currentEpisodeInfo() { Podcasts.showInPage(ep) }
            return ["kept": true, "handoffKey": currentKey ?? ""]
        }
        pinned = nil
        handoffOwned = false
        warming = false
        previous = nil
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
        cancelFade(restoreVolume: true)
        warming = false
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
            if PocketHandoff.shared.phase != .idle || UIApplication.shared.applicationState == .background {
                StreamDoctor.shared.record("native", "ignored-web-yield (bg/handoff \(PocketHandoff.shared.phase.name))")
                return
            }
            if !isPaused { pause(userInitiated: false) }
            intent = .paused // the web video plays now; nothing native to resume
            warming = false
            webVideoActive = true
            syncRemoteCommands()
            MPNowPlayingInfoCenter.default().nowPlayingInfo = nil
            // Deactivate our app process's AVAudioSession (without notifying other apps) so WebKit.GPU
            // can play YouTube audio immediately without colliding with our .playback session.
            if isPaused {
                try? AVAudioSession.sharedInstance().setActive(false)
                session = .webKit
            }
        } else if webVideoActive {
            webVideoActive = false
            syncRemoteCommands()
            updateNowPlaying()
        }
    }

    // MARK: Pocket Handoff (PocketHandoff.swift decides; these do it)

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

    /// Puts the handoff episode into the player, keeping what was there (`previous`) to put back. From the standby slot
    /// when it was pre-warmed, else opened now.
    private func takePlayer(url original: URL, key: String, at target: Double, title t: String, artist a: String, art: String?) {
        let u = original.upgradedToHTTPS
        yieldingToWeb = false // a lock during endHandoffToVideo's fade: that fade was cancelled
        if previous == nil { previous = snapshotForRestore() }
        if key != currentKey || player.currentItem == nil || player.currentItem?.status == .failed {
            if currentKey != nil { save(force: true) }
            pinned = nil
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
            if !t.isEmpty && title.isEmpty { setMeta(title: t, artist: a, art: art) }
            if ready {
                let cur = player.currentTime().seconds
                if !(cur.isFinite && abs(cur - target) <= 1.25) {
                    let tol = CMTime(seconds: 0.25, preferredTimescale: 600)
                    player.seek(to: CMTime(seconds: target, preferredTimescale: 600), toleranceBefore: tol, toleranceAfter: tol)
                }
            } else {
                startAt = target
            }
        }
        handoffOwned = true
        isVideo = false
        atEnd = false
    }

    private func snapshotForRestore() -> Previous {
        Previous(key: currentKey, url: url, upgraded: upgraded, gen: gen, position: position, rate: rate, isVideo: isVideo,
                 atEnd: atEnd, title: title, artist: artist, artURL: artURL, artwork: artwork, pinned: pinned)
    }

    /// Resign (the screen may be locking): the paired episode starts now, at volume 0, while the app can still claim the
    /// audio session (once in the background, `setActive` fails if WebKit's GPU process held audio). It replaces the
    /// old bridge of digital silence (#45): real audio keeps the hardware and the background-audio assertion alive
    /// until `startHandoff` fades it in. Nothing shows it (no Now Playing, widget or remote commands) until then.
    func warmUpHandoff(url original: URL, key: String, at: Double, rate r: Float, title t: String, artist a: String, art: String?) {
        cancelFade(restoreVolume: false)
        if r > 0 { rate = r }
        warming = true
        takePlayer(url: original, key: key, at: max(0, at), title: t, artist: a, art: art)
        webVideoActive = false // the video is paused (AppLifecycle suspended it); remote commands stay off while warming
        syncRemoteCommands()
        player.volume = 0
        if ready {
            activateSession()
            player.defaultRate = rate
            player.playImmediately(atRate: rate)
        } else {
            activateSession()
            resumeAfterReady = true // starts, still at volume 0, once it can
            player.defaultRate = rate
            player.playImmediately(atRate: rate)
        }
    }

    /// Background (the screen locked): the handoff episode plays for real. If it's already playing from the warm-up it
    /// is faded in where it is (or moved first, if the warm-up drifted); otherwise it starts now at volume 0, so iOS
    /// sees audio before `didEnterBackground` returns, and fades in once it can play. `rendered` runs once, when audio
    /// first renders.
    func startHandoff(url original: URL, key: String, at: Double, rate r: Float, title t: String, artist a: String, art: String?,
                      fadeIn: TimeInterval, rendered: @escaping () -> Void) {
        cancelFade(restoreVolume: false)
        let target = max(0, at)
        if r > 0 { rate = r }
        let wasWarm = warming
        warming = false
        takePlayer(url: original, key: key, at: target, title: t, artist: a, art: art)
        webVideoActive = false
        session = .app // as before #45: a handoff starts clean; a real call's `ended` still resumes it
        handoffStartedAt = Date()
        handoffReclaimed = false
        intent = .playing
        onRendering = rendered
        syncRemoteCommands()
        activateSession()
        player.defaultRate = rate
        if ready {
            resumeAfterReady = false
            let cur = player.currentTime().seconds
            let near = cur.isFinite && abs(cur - target) <= 1.25
            if player.volume > 0.01 && !wasWarm { player.volume = 0 }
            player.playImmediately(atRate: rate)
            if near {
                StreamDoctor.shared.record("native", "handoff-immediate t=\(Int(cur))s warm=\(wasWarm)")
                fadeTo(1, fadeIn)
            } else {
                player.volume = 0
                let token = fadeToken
                let tol = CMTime(seconds: 0.25, preferredTimescale: 600)
                player.seek(to: CMTime(seconds: target, preferredTimescale: 600), toleranceBefore: tol, toleranceAfter: tol) { [weak self] _ in
                    Task { @MainActor in
                        guard let self, !self.webVideoActive, self.fadeToken == token, self.intent == .playing else { return }
                        StreamDoctor.shared.record("native", "handoff-seek-done t=\(Int(self.position))s status=\(self.player.timeControlStatus.rawValue)")
                        if self.player.timeControlStatus == .paused { self.player.playImmediately(atRate: self.rate) }
                        self.fadeTo(1, fadeIn)
                        self.updateNowPlaying()
                    }
                }
            }
        } else {
            startAt = target
            resumeAfterReady = true
            pendingFadeIn = fadeIn
            player.volume = 0
            player.playImmediately(atRate: rate)
        }
        StreamDoctor.shared.nativeWillPlay(key: currentKey, handoff: true)
        updateNowPlaying()
        publish()
        if player.timeControlStatus == .playing { renderedNow() }
    }

    /// The handoff was prepared but the app came straight back (Control Center, Notification Center, a call banner):
    /// stop the silent episode and put back what the player held, so the mini player, the widget and Now Playing are
    /// as they were (#45: the Control Center bug).
    func cancelHandoff() {
        guard warming || previous != nil else { return }
        warming = false
        cancelFade(restoreVolume: false)
        player.pause()
        player.volume = 1
        restorePrevious(why: "cancelled")
    }

    /// Back from the lock screen to the playing video: fades the episode out, pauses it, gives the audio session and
    /// remote commands to the video, and puts back what the player held before the handoff.
    func endHandoffToVideo(fadeOut duration: TimeInterval) {
        onRendering = nil
        yieldingToWeb = true
        let finish = { [weak self] in
            guard let self else { return }
            self.yieldingToWeb = false
            self.pause(userInitiated: false)
            self.player.volume = 1.0
            self.restorePrevious(why: "to-video")
            self.setWebVideoActive(true)
        }
        let startVol = player.volume
        guard !isPaused, duration > 0, startVol > 0.01 else {
            cancelFade(restoreVolume: true)
            return finish()
        }
        rampVolume(from: startVol, to: 0.0, duration: duration, done: finish)
    }

    /// Back from the lock screen to something else (or paused during the handoff): the handoff episode stays, and the
    /// page takes it up (its foreground payload loads it into the mini player).
    func finishHandoff() {
        onRendering = nil
        previous = nil
    }

    private func restorePrevious(why: String) {
        guard let p = previous else { return }
        previous = nil
        handoffOwned = false
        onRendering = nil
        if let k = currentKey, k == p.key {
            // the handoff was this episode: its number again, and, if the handoff never really played (cancelled),
            // back to where it was (after one that played, the page takes the new place from the foreground payload)
            gen = p.gen; pinned = p.pinned; own = true
            if why == "cancelled" { seek(to: p.position) }
        } else {
            // the handoff episode goes back to standby, still warm, for the next lock
            if let item = player.currentItem, item.status != .failed, let k = currentKey, let u = url {
                standby = Standby(key: k, url: u, upgraded: upgraded, item: item, rate: rate, title: title, artist: artist, art: artURL, prewarmTask: nil)
            }
            gen = p.gen; pinned = p.pinned; isVideo = p.isVideo; rate = p.rate
            title = p.title; artist = p.artist; artURL = p.artURL; artwork = p.artwork
            ready = false; resumeAfterReady = false
            if let k = p.key, let u = p.url {
                // the page's episode, paused at its place, with the page's number again: its events reach the page
                url = u; upgraded = p.upgraded; currentKey = k; own = true; atEnd = p.atEnd
                startAt = Self.safeTime(p.position)
                setItem(Downloads.shared.localFile(for: k) ?? u)
            } else {
                // nothing was loaded: nothing again
                let nc = NotificationCenter.default
                if let endObserver { nc.removeObserver(endObserver); self.endObserver = nil }
                if let stallObserver { nc.removeObserver(stallObserver); self.stallObserver = nil }
                if let failEndObserver { nc.removeObserver(failEndObserver); self.failEndObserver = nil }
                itemObservers = []
                player.replaceCurrentItem(with: nil)
                url = nil; currentKey = nil; own = false; atEnd = false; startAt = 0
            }
            Downloads.shared.playerReleased()
        }
        StreamDoctor.shared.record("handoff", "restored \(why) key=\(StreamDoctor.short(currentKey)) t=\(Int(position))s")
        syncRemoteCommands()
        updateNowPlaying()
        publish()
        if url != nil { emit("pause") }
    }

    private func renderedNow() {
        guard let cb = onRendering else { return }
        onRendering = nil
        cb()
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
                    guard let self, !self.webVideoActive, self.intent == .playing else { return }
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

    func pause(userInitiated: Bool = true) {
        resumeAfterReady = false
        warming = false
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
                if !self.warming, let file = SharedStore.artworkFile, let jpeg = thumb?.jpegData(compressionQuality: 0.8) {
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

    func setQueue(_ items: [QueuedItem], autoplay: Bool, sleepAtEnd: Bool) {
        queue = items
        autoplayQueue = autoplay
        setSleepAtEnd(sleepAtEnd)
        syncRemoteCommands()
    }

    func setRemoteNextEnabled(_ enabled: Bool) {
        remoteNextEnabled = enabled
        syncRemoteCommands()
    }

    func setSleepAtEnd(_ on: Bool) {
        if on {
            sleepWork?.cancel(); sleepWork = nil
        }
        sleepAtEnd = on
    }

    func ackFinished(_ ids: [String]) {
        guard !ids.isEmpty else { return }
        let acked = Set(ids)
        let before = finishedKeys.count
        finishedKeys.removeAll { acked.contains($0) }
        if finishedKeys.count != before {
            UserDefaults.standard.set(finishedKeys, forKey: Self.finishedKey)
            syncRemoteCommands()
        }
    }

    private func recordFinished(_ id: String) {
        guard !id.isEmpty else { return }
        finishedKeys.removeAll { $0 == id }
        finishedKeys.append(id)
        if finishedKeys.count > Self.finishedLimit {
            finishedKeys.removeFirst(finishedKeys.count - Self.finishedLimit)
        }
        UserDefaults.standard.set(finishedKeys, forKey: Self.finishedKey)
    }

    func nextQueueItem(after key: String? = nil) -> QueuedItem? {
        let cur = key ?? currentKey
        let finished = Set(finishedKeys)
        let start: Int
        if let cur, let idx = queue.firstIndex(where: { $0.id == cur }) {
            start = idx + 1
        } else {
            start = 0
        }
        guard start < queue.count else { return nil }
        return queue[start...].first { item in
            item.id != cur && !finished.contains(item.id)
        }
    }

    func advanceToQueueItem(_ next: QueuedItem, reason: String) {
        cancelFade(restoreVolume: true)
        let inPocket = PocketHandoff.shared.isActive
        var keepHandoffOwned = false
        var keptPrevious: Previous?
        if inPocket {
            PocketHandoff.shared.didAdvanceInPocket(to: next)
            if PocketHandoff.shared.isActive {
                keepHandoffOwned = true
                keptPrevious = previous
            }
        }
        if reason == "remote-next" {
            save(force: true)
        }
        let savedPos = Self.saved()[next.id]
        let startPos = Self.safeTime(savedPos ?? next.at)
        pinned = nil
        handoffOwned = false
        if currentKey != next.id, url == next.url.upgradedToHTTPS { url = nil }
        _ = load(url: next.url, key: next.id, gen: Self.nativeGen, at: startPos, rate: next.rate > 0 ? next.rate : 1, restore: true, video: next.video)
        if keepHandoffOwned {
            handoffOwned = true
            previous = keptPrevious
        }
        setMeta(title: next.title, artist: next.show, art: next.art)
        play()
        publish()
        emit("advanced", ["id": next.id, "reason": reason])
    }

    /// At the end AVPlayer still reports "playing" for a moment; the page must hear paused.
    var isPaused: Bool { atEnd || player.timeControlStatus == .paused }

    /// Current playback position in seconds (used by StreamDoctor for handoff and stall checks).
    var currentPosition: Double { position }

    /// The player's volume (a handoff fades it in from 0).
    var volume: Float { player.volume }

    /// True when the active native item is backed by a local downloaded file.
    var isPlayingLocalFile: Bool { (player.currentItem?.asset as? AVURLAsset)?.url.isFileURL ?? false }

    /// Compact AVPlayer diagnostics for Flight Recorder logs (status, waiting reason, buffer state, volume, warm-up).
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
        return "st=\(st) rsn=\(rsn) lku=\(lku) be=\(be) buf=\(bufStr) r=\(String(format: "%.1f", player.rate)) v=\(String(format: "%.2f", player.volume)) warm=\(warming ? 1 : 0)"
    }

    /// Where playback is, or where it will start before the episode is ready.
    private var position: Double {
        let t = player.currentTime().seconds
        return ready && t.isFinite ? t : startAt
    }

    func unload() {
        sleepWork?.cancel(); sleepWork = nil
        sleepAtEnd = false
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
        warming = false
        previous = nil
        onRendering = nil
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
                                "pinned": pinned?.id ?? "",
                                "finished": finishedKeys, "sleepAtEnd": sleepAtEnd]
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
            // a warm-up stays at volume 0 until startHandoff; anything else fades in (handoff) or plays at full volume
            let volumeAfter: Float? = warming ? nil : 1
            if startAt > 1 {
                StreamDoctor.shared.record("native", "ready startAt=\(Int(startAt))s resume=\(shouldResume) local=\(isPlayingLocalFile) \(debugSummary)")
                let token = fadeToken
                let tol = shouldResume ? CMTime(seconds: 1, preferredTimescale: 600) : .zero
                player.seek(to: CMTime(seconds: startAt, preferredTimescale: 600), toleranceBefore: tol, toleranceAfter: tol) { [weak self] _ in
                    Task { @MainActor in
                        guard let self else { return }
                        if shouldResume && !self.webVideoActive && self.fadeToken == token && (self.intent == .playing || self.warming) {
                            self.activateSession()
                            self.player.defaultRate = self.rate
                            self.player.playImmediately(atRate: self.rate)
                            if let v = volumeAfter { self.fadeTo(v, fade) }
                            StreamDoctor.shared.record("native", "seek-done t=\(Int(self.position))s fade=\(fade > 0) \(self.debugSummary)")
                        }
                        self.emit("loadedmetadata"); self.updateNowPlaying()
                    }
                }
            } else {
                if shouldResume && !webVideoActive && (intent == .playing || warming) {
                    activateSession()
                    player.defaultRate = rate
                    player.playImmediately(atRate: rate)
                    if let v = volumeAfter { fadeTo(v, fade) }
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
            StreamDoctor.shared.nativeItemFailed(item.error?.localizedDescription ?? "failed")
            // the page can say why: an http-only site needs saying, a generic failure doesn't
            emit("error", ["error": HTTPSOnly.message(for: item.error, upgraded: upgraded) ?? ""])
        default: break
        }
    }

    private func playStateChanged() {
        if player.timeControlStatus == .playing { renderedNow() }
        let paused = isPaused
        guard paused != lastPaused else { return }
        lastPaused = paused
        if paused { save(force: true) }
        updateNowPlaying()
        publish()
        emit(paused ? "pause" : "play")
        // Remote play (AirPods, Lock Screen, Siri) of an episode the app started: show it in the page. Not for Pocket
        // Handoff audio, which the foreground handoff payload aligns (a restore:false load here would clear handoffOwned).
        if !paused, gen == Self.nativeGen, !handoffOwned, !warming, let ep = currentEpisodeInfo() {
            Podcasts.showInPage(ep)
        }
    }

    /// The player's rate changed. `.setRateCalled` is someone pressing play or pause: AudioEngine's own calls have set
    /// `intent` already, so a change that disagrees with it came from AVKit's or Picture in Picture's buttons, which
    /// drive the shared AVPlayer directly (#42). Any other reason (an interruption, the app going to the background, a
    /// start that failed) is the system's, and leaves the intent alone so recovery resumes.
    private func rateChanged(reason: String?) {
        guard player.currentItem != nil, !atEnd, !warming else { return }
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
            // episode (ended()) and for some route changes (onRouteChange decides those).
            let key = currentKey
            extPauseCheck?.cancel()
            extPauseCheck = Task { @MainActor [weak self] in
                try? await Task.sleep(for: .milliseconds(600))
                guard let self, !Task.isCancelled, self.currentKey == key, self.intent == .playing, self.isPaused,
                      !self.atEnd, !self.webVideoActive, !self.warming, self.player.currentItem?.status != .failed,
                      !self.isInterrupted, Date().timeIntervalSince(self.lastRouteChangeAt) > 2 else { return }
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
        // <audio> order: pause, then ended (the page saves the position on pause, then marks the episode played)
        let finishedId = currentKey
        if let finishedId, !finishedId.isEmpty {
            recordFinished(finishedId)
            var s = Self.savedEntries(); s[finishedId] = nil; UserDefaults.standard.set(s, forKey: Self.savedKey)
        }
        if sleepAtEnd {
            sleepAtEnd = false
            atEnd = true
            intent = .paused
            if !lastPaused { lastPaused = true; emit("pause") }
            StreamDoctor.shared.nativeEnded()
            syncRemoteCommands()
            updateNowPlaying()
            publish()
            emit("ended", ["sleepStopped": true, "finishedId": finishedId ?? ""])
            return
        }
        if autoplayQueue, let next = nextQueueItem(after: finishedId) {
            atEnd = true
            intent = .paused
            if !lastPaused { lastPaused = true; emit("pause") }
            StreamDoctor.shared.nativeEnded()
            emit("ended", ["finishedId": finishedId ?? "", "advancedTo": next.id])
            advanceToQueueItem(next, reason: "ended")
            return
        }
        atEnd = true
        intent = .paused
        if !lastPaused { lastPaused = true; emit("pause") }
        StreamDoctor.shared.nativeEnded()
        syncRemoteCommands()
        updateNowPlaying()
        publish()
        emit("ended", ["finishedId": finishedId ?? ""])
    }

    /// Back from the background: the page was frozen, so tell it where things stand now.
    @objc private func foreground() {
        guard url != nil else { return }
        emit("timeupdate")
        emit(isPaused ? "pause" : "play")
    }

    private func emit(_ type: String, _ extra: [String: Any] = [:]) { onEvent?(type, state().merging(extra) { a, _ in a }) }

    // MARK: the audio session: interruptions, route changes, media-services reset

    struct InterruptionInfo: Sendable {
        let began: Bool?   // nil: not a type we know
        let reason: String
        let shouldResume: Bool
    }

    nonisolated private static func interruptionInfo(_ n: Notification) -> InterruptionInfo {
        let info = n.userInfo ?? [:]
        let type = (info[AVAudioSessionInterruptionTypeKey] as? UInt).flatMap(AVAudioSession.InterruptionType.init(rawValue:))
        var reason = ""
        if let rRaw = info[AVAudioSessionInterruptionReasonKey] as? UInt, let r = AVAudioSession.InterruptionReason(rawValue: rRaw) {
            switch r {
            case .default: reason = " reason=default"
            case .appWasSuspended: reason = " reason=appWasSuspended"
            case .builtInMicMuted: reason = " reason=micMuted"
            case .routeDisconnected: reason = " reason=routeDisconnected"
            @unknown default: reason = " reason=\(rRaw)"
            }
        }
        let opts = AVAudioSession.InterruptionOptions(rawValue: info[AVAudioSessionInterruptionOptionKey] as? UInt ?? 0)
        let began: Bool? = type.map { $0 == .began }
        return InterruptionInfo(began: began, reason: reason, shouldResume: opts.contains(.shouldResume))
    }

    /// `began` is one of two things. WebKit's GPU process taking the session for a web video: we were yielding, or
    /// nothing of ours plays, or it's the stray one right after a handoff starts; no `ended` follows (`.webKit`). Or a
    /// call, Siri or an alarm while the episode plays (`.interrupted`): wait for `ended`, which says whether to resume.
    private func onInterruption(_ i: InterruptionInfo) {
        guard let began = i.began else { return }
        let doc = StreamDoctor.shared
        if began {
            let engine = doc.owner, was = intent
            let sinceHandoff = handoffStartedAt.map { Date().timeIntervalSince($0) } ?? .infinity
            let kind: SessionHolder
            if webVideoActive || yieldingToWeb || (intent != .playing && !warming) {
                kind = .webKit
            } else if intent == .playing, PocketHandoff.shared.isActive, !handoffReclaimed, sinceHandoff < 4 {
                // WebKit's dying gasp a moment into a handoff while locked: claim the session back once, 0.9 s later
                // (a real call simply declines setActive, and its `ended` resumes us)
                kind = .webKit
                handoffReclaimed = true
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.9) { [weak self] in
                    guard let self, self.intent == .playing, PocketHandoff.shared.isActive, self.isPaused else { return }
                    StreamDoctor.shared.record("recover", "post-handoff-interrupt-reclaim")
                    self.session = .app
                    self.resumeFromDoctor()
                }
            } else {
                kind = .interrupted
            }
            session = kind
            if kind == .interrupted { doc.nativeInterrupted() }
            doc.record("interrupt", "began engine=\(engine.rawValue) intent=\(was.rawValue)\(i.reason) as=\(kind.rawValue)")
        } else {
            let wasInterrupted = session == .interrupted
            session = .app
            doc.record("interrupt", "ended shouldResume=\(i.shouldResume) engine=\(doc.owner.rawValue) intent=\(intent.rawValue) was=\(wasInterrupted ? "interrupted" : "webKit")")
            guard intent == .playing else { return }
            if i.shouldResume {
                doc.nativeWillResume(at: position)
                resumeFromDoctor()
                doc.emitStatus("resumed", detail: "Resumed after interruption")
            } else {
                // Another app (e.g. Spotify/Music) took audio or iOS declined resume: do not hijack it back.
                pause(userInitiated: false)
            }
        }
    }

    private func onRouteChange(_ reason: AVAudioSession.RouteChangeReason?) {
        let route = Self.routeSummary()
        let prev = lastRoute
        lastRoute = route
        lastRouteChangeAt = Date()
        let doc = StreamDoctor.shared
        doc.record("route", "reason=\(Self.routeReasonName(reason)) \(prev) -> \(route)")
        switch reason {
        case .oldDeviceUnavailable:
            // AirPods removed or Bluetooth disconnected: respect iOS's pause so audio never blasts from the speaker.
            if intent == .playing { pause(userInitiated: false) }
            doc.emitStatus("route-unplugged", detail: route)
        case .newDeviceAvailable, .override, .categoryChange:
            // Transient Bluetooth / route re-negotiation while user intended playback (never during an active call/Siri).
            if !isInterrupted, intent == .playing, isPaused {
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.6) { [weak self] in
                    guard let self, !self.isInterrupted, self.intent == .playing, self.isPaused else { return }
                    StreamDoctor.shared.record("recover", "route-blip resume (\(route))")
                    self.resumeFromDoctor()
                }
            }
        default:
            break
        }
    }

    /// The media server restarted (Settings → Developer → Reset Media Services): every AVFoundation object is dead.
    /// A new player, observed again and handed to AVKit's view; the episode opened again at its place; the session
    /// set up again; and playing again if it was.
    private func onMediaServicesReset() {
        let doc = StreamDoctor.shared
        let resume = intent == .playing
        let pos = position
        doc.record("session", "mediaServicesWereReset engine=\(doc.owner.rawValue) intent=\(intent.rawValue)")
        session = .app
        cancelFade(restoreVolume: false)
        clearStandby()
        warming = false
        onRendering = nil
        let old = player
        if let timeObserver { old.removeTimeObserver(timeObserver); self.timeObserver = nil }
        statusObserver?.invalidate(); statusObserver = nil
        itemObservers = []
        old.replaceCurrentItem(with: nil)
        player = AVPlayer()
        observe(player)
        lastPaused = true
        onPlayerReplaced?(player)
        try? AVAudioSession.sharedInstance().setCategory(.playback, mode: isVideo ? .moviePlayback : .spokenAudio)
        if let url, let key = currentKey, !webVideoActive {
            startAt = Self.safeTime(pos)
            own = true
            ready = false
            resumeAfterReady = resume
            setItem(Downloads.shared.localFile(for: key) ?? url)
            player.volume = 1
            syncRemoteCommands()
            updateNowPlaying()
            if resume {
                doc.nativeWillResume(at: pos)
                activateSession()
                player.defaultRate = rate
                player.playImmediately(atRate: rate)
            }
        }
        doc.emitStatus("media-reset", detail: "Audio service restarted")
    }

    nonisolated static func routeSummary() -> String {
        let outs = AVAudioSession.sharedInstance().currentRoute.outputs
        if outs.isEmpty { return "none" }
        return outs.map { "\($0.portType.rawValue)(\($0.portName))" }.joined(separator: ",")
    }

    private static func routeReasonName(_ r: AVAudioSession.RouteChangeReason?) -> String {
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
        c.nextTrackCommand.addTarget { [weak self] _ in
            guard let self, let next = self.nextQueueItem() else { return .noSuchContent }
            StreamDoctor.shared.record("remote", "next-track")
            self.advanceToQueueItem(next, reason: "remote-next")
            return .success
        }
        c.nextTrackCommand.isEnabled = false
        c.previousTrackCommand.isEnabled = false
    }

    private func syncRemoteCommands() {
        setRemoteCommandsEnabled(url != nil && !webVideoActive && !warming)
    }

    private func setRemoteCommandsEnabled(_ on: Bool) {
        let c = MPRemoteCommandCenter.shared()
        c.playCommand.isEnabled = on
        c.pauseCommand.isEnabled = on
        c.togglePlayPauseCommand.isEnabled = on
        c.skipBackwardCommand.isEnabled = on
        c.skipForwardCommand.isEnabled = on
        c.changePlaybackPositionCommand.isEnabled = on
        c.nextTrackCommand.isEnabled = on && remoteNextEnabled && nextQueueItem() != nil
        c.previousTrackCommand.isEnabled = false
    }

    private func updateNowPlaying() {
        if warming { return } // a handoff that may not happen: leave Now Playing as it was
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

    #if DEBUG
    /// What Now Playing shows (SelfTest).
    var nowPlayingTitle: String? { MPNowPlayingInfoCenter.default().nowPlayingInfo?[MPMediaItemPropertyTitle] as? String }
    var remoteCommandsEnabled: Bool { MPRemoteCommandCenter.shared().playCommand.isEnabled }
    var nextTrackEnabled: Bool { MPRemoteCommandCenter.shared().nextTrackCommand.isEnabled }
    func selfTestTriggerEnded() { ended() }
    func selfTestResetQueue() {
        queue = []
        autoplayQueue = true
        sleepAtEnd = false
        remoteNextEnabled = false
        finishedKeys = []
        UserDefaults.standard.removeObject(forKey: Self.finishedKey)
        syncRemoteCommands()
    }
    #endif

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
            if session == .webKit { session = .app } // ours again
        } catch {
            StreamDoctor.shared.record("session", "setActive err=\((error as NSError).code) \(error.localizedDescription) holder=\(session.rawValue)")
        }
    }

    private func cancelFade(restoreVolume: Bool) {
        fadeToken += 1
        fadeTimer?.invalidate()
        fadeTimer = nil
        pendingFadeIn = 0
        if restoreVolume { player.volume = 1.0 }
    }

    /// To `v`, over `duration` (at once when 0).
    private func fadeTo(_ v: Float, _ duration: TimeInterval) {
        if duration > 0 { rampVolume(from: player.volume, to: v, duration: duration) } else { player.volume = v }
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
    /// Not while a handoff only warms up: it may not happen, and the widget keeps showing the page's episode.
    private func publish(reload: Bool = true) {
        if warming { return }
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

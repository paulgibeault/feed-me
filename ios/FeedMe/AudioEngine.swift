import AVFoundation
import MediaPlayer
import UIKit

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
    private var endObserver: NSObjectProtocol?
    /// An episode Siri, Shortcuts or the widget started (`start`) that the page hasn't taken up yet. Until it does, the
    /// player's events carry `nativeGen`, a number the page never uses, so the page ignores them (it still has its own
    /// episode loaded, and would otherwise save this one's place, or mark it played, under that one).
    private var pinned: EpisodeInfo?
    private static let nativeGen = -1

    private static let savedKey = "feedme.audio.saved" // [url: position], survives the app being killed

    private override init() {
        super.init()
        player.automaticallyWaitsToMinimizeStalling = true
        statusObserver = player.observe(\.timeControlStatus, options: [.new]) { [weak self] _, _ in
            Task { @MainActor in self?.playStateChanged() }
        }
        player.addPeriodicTimeObserver(forInterval: CMTime(seconds: 0.5, preferredTimescale: 600), queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.tick() }
        }
        setUpRemoteCommands()
        let nc = NotificationCenter.default
        nc.addObserver(self, selector: #selector(interrupted(_:)), name: AVAudioSession.interruptionNotification, object: nil)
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
        pinned = nil
        if webVideoActive { webVideoActive = false; setRemoteCommandsEnabled(true) }
        let u = original.upgradedToHTTPS // no plain http to the internet (HTTPS.swift)
        rate = r
        gen = g
        isVideo = video
        // the same episode, even if its feed has handed out a new address since
        if u == url || key == currentKey, let item = player.currentItem, item.status != .failed {
            own = true
            if ready { emit("loadedmetadata") }
            emit(isPaused ? "pause" : "play") // so the page's buttons match
            return ["kept": true]
        }
        let saved = restore ? Self.saved()[key] : nil
        own = saved != nil
        startAt = saved ?? at
        url = u
        upgraded = u != original
        currentKey = key
        atEnd = false
        ready = false
        artwork = nil; artURL = nil; title = ""; artist = ""
        // a downloaded episode plays from the file; it's still known by its web address
        setItem(Downloads.shared.localFile(for: key) ?? u)
        Downloads.shared.playerReleased()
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
        let item = source.isFileURL
            ? AVPlayerItem(url: source)
            : AVPlayerItem(asset: AVURLAsset(url: source, options: [AVURLAssetHTTPCookiesKey: [] as [HTTPCookie]]))
        itemObservers = [item.observe(\.status, options: [.new]) { [weak self] item, _ in
            Task { @MainActor in self?.itemStatusChanged(item) }
        }]
        if let endObserver { NotificationCenter.default.removeObserver(endObserver) }
        endObserver = NotificationCenter.default.addObserver(forName: AVPlayerItem.didPlayToEndTimeNotification, object: item, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.ended() }
        }
        player.replaceCurrentItem(with: item)
    }

    func play() {
        guard let item = player.currentItem else { return }
        if webVideoActive { webVideoActive = false; setRemoteCommandsEnabled(true) }
        if atEnd || (ready && item.duration.seconds.isFinite && player.currentTime().seconds >= item.duration.seconds - 0.5) {
            atEnd = false
            player.seek(to: .zero) // like <audio>: play after the end starts over
        }
        activateSession()
        player.defaultRate = rate
        player.playImmediately(atRate: rate)
        updateNowPlaying()
    }

    /// Yields remote commands and Now Playing while an inline web video (YouTube) is playing, so an AirPods tap
    /// doesn't unexpectedly resume a paused podcast underneath it.
    func setWebVideoActive(_ active: Bool) {
        if active {
            if !isPaused { pause() }
            webVideoActive = true
            setRemoteCommandsEnabled(false)
            MPNowPlayingInfoCenter.default().nowPlayingInfo = nil
        } else if webVideoActive {
            webVideoActive = false
            setRemoteCommandsEnabled(true)
            updateNowPlaying()
        }
    }

    func pause() {
        player.pause()
        save()
        updateNowPlaying()
    }

    /// What an AirPods stem click does.
    func toggle() {
        if isPaused { play() } else { pause() }
    }

    func seek(to t: Double) {
        guard player.currentItem != nil else { return }
        atEnd = false
        if !ready { startAt = max(0, t); return }
        player.seek(to: CMTime(seconds: max(0, t), preferredTimescale: 600), toleranceBefore: .zero, toleranceAfter: .zero) { [weak self] _ in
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
            guard let (data, resp) = try? await NativeFetch.mediaSession.data(for: req, delegate: UpgradeRedirects.shared),
                  (200..<300).contains((resp as? HTTPURLResponse)?.statusCode ?? 0),
                  data.count <= 10_000_000,
                  let image = UIImage(data: data) else { return }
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
    private var isPaused: Bool { atEnd || player.timeControlStatus == .paused }

    /// Where playback is, or where it will start before the episode is ready.
    private var position: Double {
        let t = player.currentTime().seconds
        return ready && t.isFinite ? t : startAt
    }

    func unload() {
        sleepWork?.cancel(); sleepWork = nil
        player.pause()
        if let currentKey { var s = Self.saved(); s[currentKey] = nil; UserDefaults.standard.set(s, forKey: Self.savedKey) }
        player.replaceCurrentItem(with: nil)
        url = nil; currentKey = nil; ready = false; pinned = nil; isVideo = false
        Downloads.shared.playerReleased()
        publish() // closed: the widget offers the newest episode instead
        MPNowPlayingInfoCenter.default().nowPlayingInfo = nil
        try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
    }

    func state() -> [String: Any] {
        var s: [String: Any] = ["url": url?.absoluteString ?? "", "gen": gen, "own": own,
                                "paused": isPaused, "rate": rate, "video": isVideo]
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
            if startAt > 1 {
                player.seek(to: CMTime(seconds: startAt, preferredTimescale: 600), toleranceBefore: .zero, toleranceAfter: .zero) { [weak self] _ in
                    Task { @MainActor in self?.emit("loadedmetadata"); self?.updateNowPlaying() }
                }
            } else {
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
    }

    private func tick() {
        guard ready, player.timeControlStatus != .paused else { return }
        save()
        // only while the page can hear it: calls queued to a suspended page would pile up for the whole episode
        if UIApplication.shared.applicationState == .active { emit("timeupdate") }
    }

    private func ended() {
        // <audio> order: pause, then ended (the page saves the position on pause, then marks the episode played)
        atEnd = true
        if !lastPaused { lastPaused = true; emit("pause") }
        if let currentKey { var s = Self.saved(); s[currentKey] = nil; UserDefaults.standard.set(s, forKey: Self.savedKey) }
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

    @objc private func interrupted(_ n: Notification) {
        guard let info = n.userInfo, let raw = info[AVAudioSessionInterruptionTypeKey] as? UInt,
              let type = AVAudioSession.InterruptionType(rawValue: raw) else { return }
        if type == .ended, let o = info[AVAudioSessionInterruptionOptionKey] as? UInt,
           AVAudioSession.InterruptionOptions(rawValue: o).contains(.shouldResume) {
            play()
        }
    }

    private func emit(_ type: String, _ extra: [String: Any] = [:]) { onEvent?(type, state().merging(extra) { a, _ in a }) }

    // MARK: lock screen and remote commands

    private func setUpRemoteCommands() {
        let c = MPRemoteCommandCenter.shared()
        c.playCommand.addTarget { [weak self] _ in self?.play(); return .success }
        c.pauseCommand.addTarget { [weak self] _ in self?.pause(); return .success }
        c.togglePlayPauseCommand.addTarget { [weak self] _ in self?.toggle(); return .success } // AirPods
        c.skipBackwardCommand.preferredIntervals = [15]
        c.skipBackwardCommand.addTarget { [weak self] e in
            guard let self else { return .commandFailed }
            let d = (e as? MPSkipIntervalCommandEvent)?.interval ?? 15
            self.seek(to: max(0, self.position - d)); return .success
        }
        c.skipForwardCommand.preferredIntervals = [30]
        c.skipForwardCommand.addTarget { [weak self] e in
            guard let self else { return .commandFailed }
            let d = (e as? MPSkipIntervalCommandEvent)?.interval ?? 30
            var t = self.position + d
            if let dur = self.player.currentItem?.duration.seconds, dur.isFinite { t = min(t, dur - 1) }
            self.seek(to: t); return .success
        }
        c.changePlaybackPositionCommand.addTarget { [weak self] e in
            guard let self, let e = e as? MPChangePlaybackPositionCommandEvent else { return .commandFailed }
            self.seek(to: e.positionTime); return .success
        }
        c.nextTrackCommand.isEnabled = false
        c.previousTrackCommand.isEnabled = false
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
        let s = AVAudioSession.sharedInstance()
        try? s.setCategory(.playback, mode: isVideo ? .moviePlayback : .spokenAudio)
        try? s.setActive(true)
    }

    // MARK: positions

    private static func saved() -> [String: Double] {
        UserDefaults.standard.dictionary(forKey: savedKey) as? [String: Double] ?? [:]
    }

    private func save(force: Bool = false) {
        guard ready, !atEnd, let currentKey, force || Date().timeIntervalSince(lastSave) > 5 else { return }
        let t = player.currentTime().seconds
        guard t.isFinite else { return }
        lastSave = Date()
        var s = Self.saved()
        s[currentKey] = t
        if s.count > 50 { s = Dictionary(uniqueKeysWithValues: s.suffix(40)) } // a dictionary has no order; just keep it small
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
        if SharedStore.write(snap, SharedStore.playerKey), reload { Shortcuts.reloadWidgets(WidgetKind.listening) }
    }
}

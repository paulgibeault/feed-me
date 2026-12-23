import UIKit
import WebKit

/// The app's lifecycle around the page (#45, #50): resign, background, foreground and active again. It runs Pocket
/// Handoff's lifecycle steps (PocketHandoff.swift), suspends and resumes the page's media around them, and holds a
/// foreground handoff's payload until the page's player is listening. WebViewController owns one and tells it about
/// the page (`pageCommitted`, `pageTerminated`); the bridge tells it when the player listens (`playerReady`).
@MainActor
final class AppLifecycle: NSObject {
    private weak var webView: WKWebView?
    private let video: NativeVideo
    /// A web video's Picture in Picture (WebPiP.swift): while it shows, nothing here suspends or pauses web media.
    let webPiP: WebPiP
    private let hasPage: () -> Bool
    private let emit: (String, [String: Any]) -> Void

    private var wasBackgrounded = false
    private(set) var webMediaSuspended = false
    private var webMediaToken = 0
    /// true once page JS finishes playerInit() and registers listeners (its first `audio.state` or `doctor.sync`)
    var playerReady = false
    /// Foreground handoff payload held while WebContent reloads after a background process termination.
    private var pendingForegroundPayload: (payload: [String: Any], at: Date)?
    private var pendingForegroundUnsuspended = false // the pending payload's suspendWebMedia(false) has completed

    init(webView: WKWebView, video: NativeVideo, webPiP: WebPiP, hasPage: @escaping () -> Bool, emit: @escaping (String, [String: Any]) -> Void) {
        self.webView = webView
        self.video = video
        self.webPiP = webPiP
        self.hasPage = hasPage
        self.emit = emit
        super.init()
        // PiP reported after web media was suspended (the report comes a moment after WebKit starts it, and a handoff
        // may have suspended the video meanwhile): unsuspend it, so the PiP window isn't left black with dead buttons
        webPiP.onChange = { [weak self] on in
            guard let self, on, self.webMediaSuspended else { return }
            StreamDoctor.shared.record("pip", "web-start while suspended: unsuspending")
            self.suspendWebMedia(false)
        }
        PocketHandoff.shared.onDeferredAppEvent = { [weak self] payload in
            guard let self, self.hasPage() else { return }
            let resumingVideo = (payload["handoff"] as? String == "to-video") && (payload["resume"] as? Bool == true)
            self.suspendWebMedia(false, pauseIfUnsuspending: !resumingVideo) { [weak self] in
                guard let self, self.hasPage() else { return }
                self.emit("app", payload)
            }
        }
        let nc = NotificationCenter.default
        nc.addObserver(self, selector: #selector(appWillResignActive), name: UIApplication.willResignActiveNotification, object: nil)
        nc.addObserver(self, selector: #selector(appBackground), name: UIApplication.didEnterBackgroundNotification, object: nil)
        nc.addObserver(self, selector: #selector(appForeground), name: UIApplication.willEnterForegroundNotification, object: nil)
        nc.addObserver(self, selector: #selector(appDidBecomeActive), name: UIApplication.didBecomeActiveNotification, object: nil)
    }

    deinit {
        NotificationCenter.default.removeObserver(self)
    }

    // MARK: the page

    /// A new page is loading: its player isn't listening yet.
    func pageCommitted() {
        playerReady = false
        webPiP.reset()
    }

    /// The web content process ended: the new page starts with its media not suspended.
    func pageTerminated() {
        webMediaSuspended = false
        webMediaToken += 1
        webPiP.reset()
    }

    // MARK: web media

    /// A video in full screen or Picture in Picture: AVKit's (a video feed) or WebKit's (YouTube's player in WebKit's
    /// full screen, or its PiP, WebPiP). Pocket Handoff leaves it be: from full screen iOS takes it into PiP as the app
    /// leaves, and a PiP window must go on showing it.
    private var webViewInFullscreenOrPiP: Bool {
        if video.pipActive || webPiP.active { return true }
        if #available(iOS 16.0, *), let webView {
            return webView.fullscreenState == .inFullscreen
                || webView.fullscreenState == .enteringFullscreen
                || webView.fullscreenState == .exitingFullscreen
        }
        return false
    }

    private func suspendWebMedia(_ suspend: Bool, pauseIfUnsuspending: Bool = false, completion: (() -> Void)? = nil) {
        webMediaToken += 1
        let token = webMediaToken
        guard let webView else { completion?(); return }
        if #available(iOS 15.0, *) {
            if suspend {
                if webPiP.active {
                    // A web video in Picture in Picture: suspended or paused under the PiP window, it goes black and its
                    // buttons do nothing (#45's black window). It goes on; the PiP window is the listener's to stop.
                    StreamDoctor.shared.record("pip", "kept web media playing (suspend refused)")
                } else if !webMediaSuspended {
                    webMediaSuspended = true
                    // Pause before suspending (ordered IPC) so WebKit does not tag active <video> elements as
                    // "was playing" and spuriously auto-resume them on a later unsuspend after a podcast ends.
                    webView.pauseAllMediaPlayback()
                    webView.setAllMediaPlaybackSuspended(true)
                }
                completion?()
            } else {
                guard webMediaSuspended else {
                    completion?()
                    return
                }
                webMediaSuspended = false
                // Wait for WebContent to finish unsuspending media before emitting `to-video` seek+play so
                // YouTube's playVideo() is never silently swallowed while media is still suspended.
                webView.setAllMediaPlaybackSuspended(false) { [weak self] in
                    guard let self, self.webMediaToken == token else { return }
                    if pauseIfUnsuspending {
                        self.webView?.pauseAllMediaPlayback { [weak self] in
                            guard let self, self.webMediaToken == token else { return }
                            completion?()
                        }
                    } else {
                        completion?()
                    }
                }
            }
        } else {
            webMediaSuspended = suspend
            completion?()
        }
    }

    // MARK: the app's lifecycle (iOS's notifications; the self-test calls these directly, in iOS's order)

    /// Beginning lock/app-switch transition while STILL foreground-eligible: silence WebKit media FIRST, then
    /// claim `.playback` AVAudioSession + start zero-PCM silence bridge + prepare the paired podcast item so
    /// `didEnterBackground` never collides with `WebKit.GPU` or starts a cold background `AVPlayer` without active audio IO.
    @objc func appWillResignActive() {
        let inFsOrPiP = webViewInFullscreenOrPiP
        if let payload = PocketHandoff.shared.handleAppWillResignActive(webInFullscreenOrPiP: inFsOrPiP, beforePrepare: { [weak self] in
            self?.suspendWebMedia(true)
        }), hasPage() {
            emit("app", payload)
        }
    }

    /// Locking or leaving the app: detach the video surface (unless PiP is active) so AVPlayer keeps playing audio
    /// natively in the background, and let Pocket Handoff hand a paired YouTube video playing inline to its episode
    /// (unless a video is in full screen or Picture in Picture).
    ///
    /// With no handoff, web video is left to WebKit: leaving the app (Home Screen, another app), WebKit takes a playing
    /// video into Picture in Picture itself, and it plays on there; on a lock it pauses it. It isn't paused here: this
    /// comes as WebKit is starting that PiP, often before the page can say so (WebPiP), and a video paused or suspended
    /// under a starting PiP window leaves it black with dead buttons (#45). (#78 paused it here, with web PiP off.)
    @objc func appBackground() {
        wasBackgrounded = true
        pendingForegroundPayload = nil
        video.detachForBackground()
        let payload = PocketHandoff.shared.handleAppBackground(webInFullscreenOrPiP: webViewInFullscreenOrPiP)
        if payload["handoff"] as? String == "to-audio" {
            suspendWebMedia(true)
        } else if video.pipActive || webPiP.active {
            suspendWebMedia(false) // a Picture in Picture window plays: nothing of the page's is held
        }
        if hasPage() { emit("app", payload) }
    }

    /// Returning from the lock screen: reattach any native video surface at the exact current second with no reload.
    @objc private func appForeground() {
        video.reattach()
    }

    /// Fully active again (WebKit unsuspended): complete any Pocket Handoff back to YouTube if the user returned
    /// to the paired video screen and didn't pause from AirPods while locked.
    @objc func appDidBecomeActive() {
        guard wasBackgrounded || PocketHandoff.shared.phase != .idle || webMediaSuspended else { return }
        // Back in the app with a web video in Picture in Picture (opened from the Home Screen, not PiP's own button):
        // it comes back inline, playing on, as in Safari
        if wasBackgrounded, webPiP.active {
            Task { [webPiP] in StreamDoctor.shared.record("pip", "back in the app: \(await webPiP.request("inline"))") }
        }
        wasBackgrounded = false
        let payload = PocketHandoff.shared.handleAppForeground(canResumeWeb: hasPage())
        // If this is a debounced `prepPending` blink (e.g. iOS Side-Button lock transition), keep WebKit media suspended
        // until the 350 ms timer confirms the user genuinely stayed in the foreground.
        if payload["prepPending"] as? Bool == true {
            if hasPage() { emit("app", payload) }
            return
        }
        let isHandoff = payload["handoff"] != nil
        if isHandoff {
            pendingForegroundPayload = (payload, Date())
            pendingForegroundUnsuspended = false
        }
        let resumingVideo = (payload["handoff"] as? String == "to-video") && (payload["resume"] as? Bool == true)
        suspendWebMedia(false, pauseIfUnsuspending: !resumingVideo) { [weak self] in
            guard let self else { return }
            guard isHandoff else {
                if self.hasPage() { self.emit("app", payload) }
                return
            }
            // Media is unsuspended. Deliver now if the page's player is listening; otherwise leave it pending
            // for the page's first audio.state / doctor.sync (after a WebContent reload) to flush exactly once.
            self.pendingForegroundUnsuspended = true
            if self.hasPage(), self.playerReady { self.flushPendingForegroundPayload(afterReload: false) }
        }
    }

    /// Delivers the pending foreground handoff payload at most once, and only after WebKit media has finished
    /// unsuspending (so a `to-video` seek+play is never swallowed). Re-reads native state so a listener who paused
    /// from AirPods while WebContent reloaded gets `sync-paused` rather than a stale `kept-audio`.
    /// `afterReload`: the page reloaded while the payload waited, so drop it unless it is recent and native still
    /// holds that handoff episode.
    func flushPendingForegroundPayload(afterReload: Bool = true) {
        guard pendingForegroundUnsuspended, let entry = pendingForegroundPayload else { return }
        pendingForegroundPayload = nil
        var pending = entry.payload
        let audioId = pending["audioId"] as? String ?? ""
        let stillHeld = !audioId.isEmpty && AudioEngine.shared.currentKey == audioId
        if afterReload, !(Date().timeIntervalSince(entry.at) <= 30 && stillHeld) { return }
        if stillHeld, pending["handoff"] as? String == "kept-audio" {
            pending["audioT"] = AudioEngine.shared.currentPosition
            if AudioEngine.shared.isPaused {
                pending["handoff"] = "sync-paused"
            }
        }
        // when the page got it, after didBecomeActive: the first return to the video took ~6 s on a device (#45)
        StreamDoctor.shared.record("handoff", "delivered \(pending["handoff"] as? String ?? "-") +\(Int(Date().timeIntervalSince(entry.at) * 1000))ms reload=\(afterReload)")
        emit("app", pending)
    }
}

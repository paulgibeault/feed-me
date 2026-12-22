import AVKit
import SafariServices
import UIKit
import WebKit

/// Hosts the Feed Me page bundled in the app (`AppScheme`, feedme-app://app/index.html) and answers the page's
/// `window.native` calls. Pages from anywhere else open in a Safari sheet and never see the bridge.
final class WebViewController: UIViewController, WKNavigationDelegate, WKUIDelegate, WKScriptMessageHandlerWithReply, WKDownloadDelegate, AVPlayerViewControllerDelegate {
    private var webView: WKWebView!
    private weak var videoController: AVPlayerViewController?
    private var pipController: AVPlayerViewController? // retained only while Picture in Picture is active
    private var pipActive = false
    private var wasBackgrounded = false
    private var webMediaSuspended = false
    private var webMediaToken = 0
    /// Foreground handoff payload held while WebContent reloads after a background process termination.
    private var pendingForegroundPayload: (payload: [String: Any], at: Date)?
    private var pendingForegroundUnsuspended = false // the pending payload's suspendWebMedia(false) has completed
    private let home: URL = {
        #if DEBUG
        // a launch argument (-FeedMeURL http://mac.local:8080/index.html) points a development build at a served copy
        if let s = UserDefaults.standard.string(forKey: "FeedMeURL"), let u = URL(string: s) { return u }
        #endif
        return AppScheme.home
    }()
    private var hasPage = false // a page has loaded at least once; later failures leave it on screen
    private var playerReady = false // true once page JS finishes playerInit() and registers listeners
    private var downloads: [ObjectIdentifier: URL] = [:]
    private var lastExternal: (URL, Date)?
    private let errorView = UIStackView()
    private var migration: Migration? // the one run allowed at a time; a run that is no longer this one is ignored
    private var pageStyle: UIUserInterfaceStyle = .unspecified // the page's theme (bridge `theme`)
    private var syncTask: UIBackgroundTaskIdentifier = .invalid // app.keepAlive: a sync finishing as the app leaves
    private var syncTaskEnd: DispatchWorkItem?

    override func loadView() {
        let config = WKWebViewConfiguration()
        config.allowsInlineMediaPlayback = true
        config.mediaTypesRequiringUserActionForPlayback = []
        config.allowsPictureInPictureMediaPlayback = true
        config.applicationNameForUserAgent = "FeedMeApp/\(Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "0")"

        config.setURLSchemeHandler(ImageStore.shared, forURLScheme: ImageStore.scheme) // pictures saved for offline
        config.setURLSchemeHandler(AppScheme.shared, forURLScheme: AppScheme.scheme) // the page itself
        let uc = config.userContentController
        uc.addScriptMessageHandler(self, contentWorld: .page, name: "feedme")
        uc.addUserScript(WKUserScript(source: Self.bridgeScript(), injectionTime: .atDocumentStart, forMainFrameOnly: true))

        webView = WKWebView(frame: .zero, configuration: config)
        webView.navigationDelegate = self
        webView.uiDelegate = self
        webView.allowsBackForwardNavigationGestures = false // the page has its own edge swipe
        webView.scrollView.contentInsetAdjustmentBehavior = .never // the page pads for the notch itself
        // the page's own background (Assets: AppBackground, the page's --bg in light and dark), shared with the launch
        // screen, so there's no white flash in dark mode before the page paints
        let bg = UIColor(named: "AppBackground") ?? .systemBackground
        webView.isOpaque = false
        webView.backgroundColor = bg
        webView.scrollView.backgroundColor = bg
        webView.underPageBackgroundColor = bg
        // an app, not a page: no rubber band of the whole page (the lists scroll and bounce inside it), and no link
        // previews on long press (links open in a Safari sheet on tap)
        webView.scrollView.bounces = false
        webView.allowsLinkPreview = false
        #if DEBUG
        webView.isInspectable = true
        #endif
        view = webView
        setUpErrorView()

        AudioEngine.shared.onEvent = { [weak self] type, state in self?.emit("audio", ["type": type].merging(state) { a, _ in a }) }
        StreamDoctor.shared.onEvent = { [weak self] state in self?.emit("doctor", state) }
        StreamDoctor.shared.onDeferredAppEvent = { [weak self] payload in
            guard let self, self.hasPage else { return }
            let resumingVideo = (payload["handoff"] as? String == "to-video") && (payload["resume"] as? Bool == true)
            self.suspendWebMedia(false, pauseIfUnsuspending: !resumingVideo) { [weak self] in
                guard let self, self.hasPage else { return }
                self.emit("app", payload)
            }
        }
        Downloads.shared.onEvent = { [weak self] state in self?.emit("download", state) }
        IntentInbox.shared.deliver = { [weak self] x in self?.emit("intent", x) } // Siri, Shortcuts, links (Shortcuts.swift)
        _ = NetState.shared // start watching the network now, so the first answer isn't a guess
        _ = StreamDoctor.shared // start audio session / route / network guardians before any playback begins
        let nc = NotificationCenter.default
        nc.addObserver(self, selector: #selector(appWillResignActive), name: UIApplication.willResignActiveNotification, object: nil)
        nc.addObserver(self, selector: #selector(appBackground), name: UIApplication.didEnterBackgroundNotification, object: nil)
        nc.addObserver(self, selector: #selector(appForeground), name: UIApplication.willEnterForegroundNotification, object: nil)
        nc.addObserver(self, selector: #selector(appDidBecomeActive), name: UIApplication.didBecomeActiveNotification, object: nil)
        // the network came back or changed: the page sends what waits (sync's outbox, the Home outbox)
        nc.addObserver(forName: NetState.changed, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { if let self, self.hasPage { self.emit("net", NetState.shared.state) } }
        }
    }

    /// app.keepAlive: the page's sync on leaving (with changes to send) holds the app awake until it's done, at most
    /// 25 s (iOS gives about 30), so the write isn't cut off as the app is suspended (#59).
    private func keepAlive(_ on: Bool) {
        syncTaskEnd?.cancel(); syncTaskEnd = nil
        if on {
            if syncTask == .invalid {
                syncTask = UIApplication.shared.beginBackgroundTask(withName: "FeedMeSync") { [weak self] in
                    MainActor.assumeIsolated { self?.keepAlive(false) }
                }
            }
            let end = DispatchWorkItem { [weak self] in MainActor.assumeIsolated { self?.keepAlive(false) } }
            syncTaskEnd = end
            DispatchQueue.main.asyncAfter(deadline: .now() + 25, execute: end)
        } else if syncTask != .invalid {
            UIApplication.shared.endBackgroundTask(syncTask)
            syncTask = .invalid
        }
    }

    deinit {
        NotificationCenter.default.removeObserver(self)
    }

    private var webViewInFullscreenOrPiP: Bool {
        if #available(iOS 16.0, *) {
            return pipActive
                || webView.fullscreenState == .inFullscreen
                || webView.fullscreenState == .enteringFullscreen
                || webView.fullscreenState == .exitingFullscreen
        }
        return pipActive
    }

    private func suspendWebMedia(_ suspend: Bool, pauseIfUnsuspending: Bool = false, completion: (() -> Void)? = nil) {
        webMediaToken += 1
        let token = webMediaToken
        if #available(iOS 15.0, *) {
            if suspend {
                if !webMediaSuspended {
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
                        self.webView.pauseAllMediaPlayback { [weak self] in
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

    /// Beginning lock/app-switch transition while STILL foreground-eligible: silence WebKit media FIRST, then
    /// claim `.playback` AVAudioSession + start zero-PCM silence bridge + prepare the paired podcast item so
    /// `didEnterBackground` never collides with `WebKit.GPU` or starts a cold background `AVPlayer` without active audio IO.
    @objc private func appWillResignActive() {
        let inFsOrPiP = webViewInFullscreenOrPiP
        if let payload = StreamDoctor.shared.handleAppWillResignActive(webInFullscreenOrPiP: inFsOrPiP, beforePrepare: { [weak self] in
            self?.suspendWebMedia(true)
        }), hasPage {
            emit("app", payload)
        }
    }

    /// Locking or leaving the app: detach the video surface (unless PiP is active) so AVPlayer keeps playing audio
    /// natively in the background, and let StreamDoctor run synchronous Pocket Handoff when a paired YouTube video
    /// is playing (unless the web video is entering fullscreen/PiP).
    @objc private func appBackground() {
        wasBackgrounded = true
        pendingForegroundPayload = nil
        if let vc = videoController, !pipActive { vc.player = nil }
        let payload = StreamDoctor.shared.handleAppBackground(webInFullscreenOrPiP: webViewInFullscreenOrPiP)
        if payload["handoff"] as? String == "to-audio" {
            suspendWebMedia(true)
        } else if payload["pip"] as? Bool == true {
            suspendWebMedia(false)
        }
        if hasPage { emit("app", payload) }
    }

    /// Returning from the lock screen: reattach any native video surface at the exact current second with no reload.
    @objc private func appForeground() {
        if let vc = videoController, vc.player == nil { vc.player = AudioEngine.shared.avPlayer }
    }

    /// Fully active again (WebKit unsuspended): complete any Pocket Handoff back to YouTube if the user returned
    /// to the paired video screen and didn't pause from AirPods while locked.
    @objc private func appDidBecomeActive() {
        guard wasBackgrounded || StreamDoctor.shared.checkpoint.handoffActive || StreamDoctor.shared.handoffPrepared || webMediaSuspended else { return }
        wasBackgrounded = false
        let payload = StreamDoctor.shared.handleAppForeground(canResumeWeb: hasPage)
        // If this is a debounced `prepPending` blink (e.g. iOS Side-Button lock transition), keep WebKit media suspended
        // until the 350 ms timer confirms the user genuinely stayed in the foreground.
        if payload["prepPending"] as? Bool == true {
            if hasPage { emit("app", payload) }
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
                if self.hasPage { self.emit("app", payload) }
                return
            }
            // Media is unsuspended. Deliver now if the page's player is listening; otherwise leave it pending
            // for the page's first audio.state / doctor.sync (after a WebContent reload) to flush exactly once.
            self.pendingForegroundUnsuspended = true
            if self.hasPage, self.playerReady { self.flushPendingForegroundPayload(afterReload: false) }
        }
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        #if DEBUG
        OfflineGuard.block(webView) { [weak self] in self?.load() } // the self-tests' no-internet mode (OfflineGuard.swift)
        #else
        load()
        #endif
    }

    override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        applyPageStyle()
    }

    /// Light, Sepia or Dark chosen in the page's settings: the window takes that style, so the status bar's text is
    /// dark on a light page and light on a dark one. Auto (.unspecified) follows the iPhone's appearance, as the page
    /// does. (The page's own Auto reads prefers-color-scheme, which this override would change, so Auto never sets one.)
    private func applyPageStyle() {
        guard let w = view.window, w.overrideUserInterfaceStyle != pageStyle else { return }
        w.overrideUserInterfaceStyle = pageStyle
    }

    // MARK: loading (the bundled page; the first time, after copying the data the HA-loaded app kept)

    private func load() {
        errorView.isHidden = true
        webView.scrollView.accessibilityElementsHidden = false
        if AppScheme.isApp(home) && Migration.needed { return migrate() }
        webView.load(URLRequest(url: home, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 12))
    }

    private func migrate() {
        guard migration == nil else { return } // one is running (Try again, or a reload while it runs)
        let m = Migration(in: view)
        migration = m
        Task {
            do {
                _ = try await m.run()
                guard migration === m else { return discarded(m) }
                migration = nil
                load()
            } catch {
                guard migration === m else { return discarded(m) }
                migration = nil
                NSLog("FeedMe migration failed: %@", error.localizedDescription)
                migrationFailed()
            }
        }
        // it takes about a second; don't leave an empty screen if WebKit never answers
        var timeout = 60.0
        #if DEBUG
        if UserDefaults.standard.double(forKey: "FeedMeMigrationTimeout") > 0 { timeout = UserDefaults.standard.double(forKey: "FeedMeMigrationTimeout") }
        #endif
        watch(m, after: timeout, lastChance: false)
    }

    /// Gives up on a run that takes too long: it is cancelled (never writes or marks done after this) before the
    /// person can choose to continue without it. One that is already writing into the new origin gets one more period,
    /// so that the page doesn't start on half-written storage unless WebKit really is stuck.
    private func watch(_ m: Migration, after seconds: Double, lastChance: Bool) {
        DispatchQueue.main.asyncAfter(deadline: .now() + seconds) { [weak self] in
            guard let self, self.migration === m else { return }
            if m.importing && !lastChance {
                NSLog("FeedMe migration still writing; waiting once more")
                return self.watch(m, after: seconds, lastChance: true)
            }
            NSLog("FeedMe migration timed out")
            self.migration = nil
            m.cancel()
            self.migrationFailed()
        }
    }

    private func discarded(_ m: Migration) {
        NSLog("FeedMe migration: a run that timed out has ended; it was cancelled, so it wrote nothing more and isn't marked done")
        #if DEBUG
        SelfTest.discardedMigrations += 1
        #endif
    }

    private func migrationFailed() {
        showError("Feed Me couldn't move your feeds and settings over to this version. If you continue without them, "
                  + "it tries again the next time you open the app; your old data stays safe until then.", skip: "Continue without them")
        #if DEBUG
        // self-test (-FeedMeMigrationContinue YES): press Continue, as the person would
        if UserDefaults.standard.bool(forKey: "FeedMeMigrationContinue") {
            NSLog("SELFTEST pressing Continue without them")
            DispatchQueue.main.asyncAfter(deadline: .now() + 1) { [weak self] in self?.skipButton.sendActions(for: .primaryActionTriggered) }
        }
        #endif
    }

    static func bridgeScript() -> String {
        let url = Bundle.main.url(forResource: "bridge", withExtension: "js")!
        var info: [String: Any] = [
            "caps": ["audio", "video", "doctor", "openApp", "fetch", "download", "net", "images", "auth", "icons", "share", "haptics", "announce", "theme", "keepAlive"],
            "ha": HAAuth.shared.haURL ?? NSNull(), // Home Assistant's address, null until it's connected (Auth.swift)
            "bridge": 1,
            "app": Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "",
        ]
        info["caps"] = (info["caps"] as? [String] ?? []) + Shortcuts.caps // Siri, Shortcuts, widgets (Shortcuts.swift)
        #if DEBUG
        info["debug"] = true // a Debug build: the page's Connect takes a loopback http address (the mocks), as normalize does
        // another copy of the YouTube player page (site/yt.html), e.g. -ytWrapper http://localhost:8612/yt.html
        if let s = UserDefaults.standard.string(forKey: "ytWrapper") { info["ytWrapper"] = s }
        #endif
        let json = String(data: try! JSONSerialization.data(withJSONObject: info), encoding: .utf8)!
        return try! String(contentsOf: url, encoding: .utf8).replacingOccurrences(of: "__INFO__", with: json)
    }

    // MARK: bridge

    private func isFeedMe(_ frame: WKFrameInfo) -> Bool {
        frame.isMainFrame && frame.securityOrigin.host == home.host && frame.securityOrigin.port == (home.port ?? 0)
            && frame.securityOrigin.protocol == home.scheme
    }

    func userContentController(_ uc: WKUserContentController, didReceive message: WKScriptMessage, replyHandler: @escaping (Any?, String?) -> Void) {
        guard isFeedMe(message.frameInfo) else { return replyHandler(nil, "Not allowed from this page") }
        guard let body = message.body as? [String: Any], let method = body["method"] as? String else {
            return replyHandler(nil, "Bad message")
        }
        let args = body["args"] as? [String: Any] ?? [:]
        let audio = AudioEngine.shared
        // NaN and ∞ from the page → 0: Int(_:) traps on them (and on numbers too large for an Int, hence int())
        func num(_ k: String) -> Double { let d = (args[k] as? NSNumber)?.doubleValue ?? 0; return d.isFinite ? d : 0 }
        func int(_ k: String) -> Int { let d = num(k); return abs(d) < 1e15 ? Int(d) : 0 }
        switch method {
        case "audio.load":
            guard let s = args["url"] as? String, let u = URL(string: s), u.isWebURL else { return replyHandler(nil, "Bad URL") }
            // `dl` is the episode's download key (its article id), so a saved file is found even if the URL changed
            replyHandler(audio.load(url: u, key: args["dl"] as? String ?? s, gen: int("gen"), at: num("at"), rate: Float(num("rate") > 0 ? num("rate") : 1),
                                    restore: args["restore"] as? Bool ?? false, video: args["video"] as? Bool ?? false), nil)
        case "audio.sleep": audio.sleep(after: num("secs")); replyHandler(true, nil)
        case "audio.play": audio.play(); replyHandler(true, nil)
        case "audio.pause": audio.pause(); replyHandler(true, nil)
        case "audio.seek": audio.seek(to: num("t")); replyHandler(true, nil)
        case "audio.rate": audio.setRate(Float(num("r") > 0 ? num("r") : 1)); replyHandler(true, nil)
        case "audio.yield": audio.setWebVideoActive(args["active"] as? Bool ?? false); replyHandler(true, nil)
        case "audio.video":
            presentVideo(play: args["play"] as? Bool ?? true)
            replyHandler(true, nil)
        case "audio.meta":
            audio.setMeta(title: args["title"] as? String ?? "", artist: args["artist"] as? String ?? "",
                          art: (args["art"] as? String).flatMap { $0.isEmpty ? nil : URL(string: $0, relativeTo: webView.url)?.absoluteString })
            replyHandler(true, nil)
        case "audio.unload":
            if let vc = videoController { vc.player = nil; vc.dismiss(animated: true) }
            audio.unload(); replyHandler(true, nil)
        case "audio.state":
            playerReady = true
            replyHandler(audio.state(), nil)
            flushPendingForegroundPayload()
        case "doctor.sync":
            playerReady = true
            StreamDoctor.shared.syncFromPage(args)
            flushPendingForegroundPayload()
            replyHandler(true, nil)
        case "doctor.log":
            replyHandler(StreamDoctor.shared.snapshot(), nil)
        case "doctor.clear":
            StreamDoctor.shared.clearLog()
            replyHandler(true, nil)
        case "doctor.reset":
            StreamDoctor.shared.resetAll()
            replyHandler(true, nil)
        case "doctor.note":
            StreamDoctor.shared.record(args["tag"] as? String ?? "web", args["detail"] as? String ?? "")
            replyHandler(true, nil)
        case "openApp": // Universal Link handoff to a native app (e.g. YouTube), falling back to a Safari sheet
            guard let s = args["url"] as? String, let u = URL(string: s), u.isWebURL else {
                return replyHandler(nil, "Bad URL")
            }
            openInAppOrSafari(u, replyHandler: replyHandler)
        case "download.start":
            guard let k = args["key"] as? String, let u = args["url"] as? String else { return replyHandler(nil, "Bad download") }
            Downloads.shared.start(key: k, url: u, wifiOnly: args["wifiOnly"] as? Bool ?? false)
            replyHandler(true, nil)
        case "download.remove":
            guard let k = args["key"] as? String else { return replyHandler(nil, "Bad download") }
            Downloads.shared.remove(k)
            replyHandler(true, nil)
        case "download.list":
            let keys = args["keys"] as? [String] ?? []
            Task { replyHandler(await Downloads.shared.list(keys), nil) }
        case "download.all":
            Task { replyHandler(await Downloads.shared.all(), nil) }
        case "net": replyHandler(NetState.shared.state, nil)
        case "app.keepAlive": keepAlive(args["on"] as? Bool ?? false); replyHandler(true, nil)
        case "icon.save": // a site's icon, from the site itself (the page finds it; see findIcon in index.html)
            guard let s = args["url"] as? String, let u = URL(string: s), u.isWebURL else { return replyHandler(nil, "Bad URL") }
            Task {
                do { replyHandler(try await ImageStore.shared.saveIcon(u, fresh: args["fresh"] as? Bool ?? false), nil) }
                catch { replyHandler(nil, error.localizedDescription) }
            }
        case "share": // web links only (an article's link)
            guard let s = args["url"] as? String, let u = URL(string: s), u.isWebURL else { return replyHandler(nil, "Bad URL") }
            share(u, title: args["title"] as? String ?? "")
            replyHandler(true, nil)
        case "haptic":
            switch args["style"] as? String {
            case "success": UINotificationFeedbackGenerator().notificationOccurred(.success)
            case "selection": UISelectionFeedbackGenerator().selectionChanged()
            case "medium": UIImpactFeedbackGenerator(style: .medium).impactOccurred()
            default: UIImpactFeedbackGenerator(style: .light).impactOccurred()
            }
            replyHandler(true, nil)
        case "theme": // the page's theme: the status bar (and the system's sheets) follow it; Auto follows the iPhone
            pageStyle = args["style"] as? String == "dark" ? .dark : args["style"] as? String == "light" ? .light : .unspecified
            applyPageStyle()
            replyHandler(true, nil)
        case "announce": // a message for VoiceOver (a toast), spoken by iOS itself
            if let t = args["text"] as? String, !t.isEmpty, UIAccessibility.isVoiceOverRunning {
                UIAccessibility.post(notification: .announcement, argument: t)
            }
            replyHandler(true, nil)
        case "image.save":
            guard let s = args["url"] as? String, let u = URL(string: s), u.isWebURL else { return replyHandler(nil, "Bad URL") }
            Task {
                do { replyHandler(try await ImageStore.shared.save(u), nil) }
                catch { replyHandler(nil, error.localizedDescription) }
            }
        case "image.prune": ImageStore.shared.prune(olderThan: max(1, num("days"))); replyHandler(true, nil)
        case "fetch":
            guard let s = args["url"] as? String, let u = URL(string: s) else { return replyHandler(nil, "Bad URL") }
            let timeout = num("timeout") > 0 ? num("timeout") : 20
            Task {
                do { replyHandler(try await NativeFetch.fetch(u, timeout: timeout, binary: args["binary"] as? Bool ?? false), nil) }
                catch { replyHandler(nil, (error as NSError).code == NSURLErrorTimedOut ? "Timed out" : error.localizedDescription) }
            }
        default:
            if !Shortcuts.handle(method, args, replyHandler) && !HAAuth.shared.handle(method, args, webView, replyHandler) {
                replyHandler(nil, "Unknown method \(method)")
            }
        }
    }

    private func emit(_ event: String, _ data: [String: Any]) {
        guard let d = try? JSONSerialization.data(withJSONObject: data), let json = String(data: d, encoding: .utf8) else { return }
        webView.evaluateJavaScript("window.native && window.native._emit(\(Self.quote(event)), \(json))", in: nil, in: .page)
    }

    private static func quote(_ s: String) -> String {
        String(data: try! JSONSerialization.data(withJSONObject: [s]), encoding: .utf8)!.dropFirst().dropLast().description
    }

    // MARK: navigation

    /// Only Feed Me itself stays in the app; everything else (articles, the hub, YouTube) opens in a Safari sheet, as
    /// links from the Home Screen web app open in a browser view. (Home Assistant sign-in is a native sheet.)
    /// Frames inside the page load whatever they ask for: the YouTube player page (site/yt.html on github.io) and the
    /// player in it, and embeds in articles. They never see the bridge (`isFeedMe`).
    private func staysInApp(_ url: URL) -> Bool {
        if AppScheme.isApp(home) { return AppScheme.isApp(url) || url.scheme == "about" }
        guard url.scheme == home.scheme, url.host == home.host, url.port == home.port else { return url.scheme == "about" }
        var dir = home.deletingLastPathComponent().path // a development copy: its folder ("/" for range_serve.py)
        if !dir.hasSuffix("/") { dir += "/" }
        return url.path.hasPrefix(dir)
    }

    func webView(_ webView: WKWebView, decidePolicyFor action: WKNavigationAction, decisionHandler: @escaping (WKNavigationActionPolicy) -> Void) {
        // <a download> (OPML export) becomes a file to share (main frame only)
        if action.shouldPerformDownload { return decisionHandler(action.sourceFrame.isMainFrame ? .download : .cancel) }
        guard let url = action.request.url, action.targetFrame?.isMainFrame ?? true else { return decisionHandler(.allow) }
        if action.targetFrame == nil || !staysInApp(url) {
            openExternal(url)
            return decisionHandler(.cancel)
        }
        decisionHandler(.allow)
    }

    // target=_blank links and window.open: never a second web view
    func webView(_ webView: WKWebView, createWebViewWith config: WKWebViewConfiguration, for action: WKNavigationAction, windowFeatures: WKWindowFeatures) -> WKWebView? {
        if let url = action.request.url { openExternal(url) }
        return nil
    }

    private func openExternal(_ url: URL) {
        // window.open returns null here, and the page then tries location.href with the same URL: open it once
        if let (last, at) = lastExternal, last == url, Date().timeIntervalSince(at) < 2 { return }
        lastExternal = (url, Date())
        guard url.isWebURL else {
            if url.scheme?.lowercased() == "mailto" { UIApplication.shared.open(url) }
            return
        }
        let safari = SFSafariViewController(url: url)
        safari.dismissButtonStyle = .close
        (presentedViewController ?? self).present(safari, animated: true)
    }

    /// Tries a Universal Link first (e.g. opening YouTube at the current timestamp in the YouTube app); if no app
    /// handles the link, opens it in the usual Safari sheet instead.
    private func openInAppOrSafari(_ url: URL, replyHandler: @escaping (Any?, String?) -> Void) {
        UIApplication.shared.open(url, options: [.universalLinksOnly: true]) { [weak self] opened in
            if opened {
                replyHandler(["app": true], nil)
            } else {
                self?.openExternal(url)
                replyHandler(["app": false], nil)
            }
        }
    }

    // MARK: native video player (AVKit over AudioEngine's shared AVPlayer)

    private func presentVideo(play: Bool) {
        let audio = AudioEngine.shared
        guard audio.currentKey != nil else { return }
        if play { audio.play() }
        if let vc = videoController, vc.presentingViewController != nil {
            if vc.player == nil { vc.player = audio.avPlayer }
            return
        }
        let vc = AVPlayerViewController()
        vc.player = audio.avPlayer
        vc.allowsPictureInPicturePlayback = true
        vc.canStartPictureInPictureAutomaticallyFromInline = true
        vc.updatesNowPlayingInfoCenter = false // AudioEngine owns Lock Screen metadata and ±15/30 s controls
        vc.delegate = self
        videoController = vc
        (presentedViewController ?? self).present(vc, animated: true)
    }

    func playerViewControllerWillStartPictureInPicture(_ vc: AVPlayerViewController) {
        pipActive = true
        pipController = vc
    }

    func playerViewControllerDidStopPictureInPicture(_ vc: AVPlayerViewController) {
        pipActive = false
        pipController = nil
    }

    func playerViewController(_ vc: AVPlayerViewController, restoreUserInterfaceForPictureInPictureStopWithCompletionHandler done: @escaping (Bool) -> Void) {
        if vc.presentingViewController == nil {
            videoController = vc
            (presentedViewController ?? self).present(vc, animated: true) { done(true) }
        } else {
            done(true)
        }
    }

    /// Delivers the pending foreground handoff payload at most once, and only after WebKit media has finished
    /// unsuspending (so a `to-video` seek+play is never swallowed). Re-reads native state so a listener who paused
    /// from AirPods while WebContent reloaded gets `sync-paused` rather than a stale `kept-audio`.
    /// `afterReload`: the page reloaded while the payload waited, so drop it unless it is recent and native still
    /// holds that handoff episode.
    private func flushPendingForegroundPayload(afterReload: Bool = true) {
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
        emit("app", pending)
    }

    func webView(_ webView: WKWebView, didCommit navigation: WKNavigation!) {
        playerReady = false
        IntentInbox.shared.pageGone() // a new page: hold intents until it says it's ready
    }

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        hasPage = true
        errorView.isHidden = true
        webView.scrollView.accessibilityElementsHidden = false
        #if DEBUG
        SelfTest.pageLoaded(webView)
        SelfTest.bundleCheck(webView)
        Tour.pageLoaded(webView)
        StoreShots.pageLoaded(webView)
        #endif
    }

    func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
        NSLog("FeedMe load failed: %@", error.localizedDescription)
        if (error as NSError).code == NSURLErrorCancelled { return }
        if hasPage { return } // keep what's on screen
        showError("Feed Me couldn't open.")
    }

    func webView(_ webView: WKWebView, decidePolicyFor response: WKNavigationResponse, decisionHandler: @escaping (WKNavigationResponsePolicy) -> Void) {
        decisionHandler(response.canShowMIMEType ? .allow : response.isForMainFrame ? .download : .cancel)
    }

    // MARK: downloads → share sheet

    func webView(_ webView: WKWebView, navigationAction: WKNavigationAction, didBecome download: WKDownload) { download.delegate = self }
    func webView(_ webView: WKWebView, navigationResponse: WKNavigationResponse, didBecome download: WKDownload) { download.delegate = self }

    func download(_ download: WKDownload, decideDestinationUsing response: URLResponse, suggestedFilename: String, completionHandler: @escaping (URL?) -> Void) {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let base = (suggestedFilename as NSString).lastPathComponent
        let safe = base.isEmpty || base == "." || base == ".." || base == "/" ? "download" : base
        let dest = dir.appendingPathComponent(safe)
        downloads[ObjectIdentifier(download)] = dest
        completionHandler(dest)
    }

    func downloadDidFinish(_ download: WKDownload) {
        guard let file = downloads.removeValue(forKey: ObjectIdentifier(download)) else { return }
        let share = UIActivityViewController(activityItems: [file], applicationActivities: nil)
        share.popoverPresentationController?.sourceView = view
        (presentedViewController ?? self).present(share, animated: true)
    }

    /// The system share sheet for an article's link (the page's Share button), with its title as the subject in Mail.
    private func share(_ url: URL, title: String) {
        let sheet = UIActivityViewController(activityItems: [ShareLink(url: url, title: title)], applicationActivities: nil)
        sheet.popoverPresentationController?.sourceView = view
        (presentedViewController ?? self).present(sheet, animated: true)
    }

    private final class ShareLink: NSObject, UIActivityItemSource {
        let url: URL, title: String
        init(url: URL, title: String) { self.url = url; self.title = title }
        func activityViewControllerPlaceholderItem(_ c: UIActivityViewController) -> Any { url }
        func activityViewController(_ c: UIActivityViewController, itemForActivityType t: UIActivity.ActivityType?) -> Any? { url }
        func activityViewController(_ c: UIActivityViewController, subjectForActivityType t: UIActivity.ActivityType?) -> String { title }
    }

    func download(_ download: WKDownload, didFailWithError error: Error, resumeData: Data?) {
        downloads[ObjectIdentifier(download)] = nil
        NSLog("FeedMe download failed: %@", error.localizedDescription)
    }

    func webViewWebContentProcessDidTerminate(_ webView: WKWebView) {
        StreamDoctor.shared.record("web", "content-process-terminated")
        hasPage = false // nothing on screen now
        webMediaSuspended = false
        webMediaToken += 1
        IntentInbox.shared.pageGone() // hold intents until the new page is ready
        // a page that keeps crashing the web content process would reload forever: after a few in a row, the error view
        let now = Date()
        contentCrashes = contentCrashes.filter { now.timeIntervalSince($0) < Self.crashWindow } + [now]
        guard contentCrashes.count < Self.crashLimit else {
            StreamDoctor.shared.record("web", "content-process-crash-loop count=\(contentCrashes.count)")
            return showError("Feed Me's page keeps closing unexpectedly.")
        }
        load()
    }
    private var contentCrashes: [Date] = []
    private static let crashLimit = 3, crashWindow: TimeInterval = 60 // 3 crashes within a minute

    // MARK: no page at all

    private let errorLabel = UILabel()
    private lazy var skipButton = UIButton(configuration: .bordered(), primaryAction: UIAction(title: "Continue") { [weak self] _ in
        Migration.skipForNow() // for this launch only; the old data stays where it is, and the next launch tries again
        self?.load()
    })

    private func setUpErrorView() {
        errorLabel.numberOfLines = 0
        errorLabel.textAlignment = .center
        errorLabel.textColor = .secondaryLabel
        // the iPhone's text size, as the page's own text follows it (Dynamic Type); the buttons' titles follow it already
        errorLabel.font = .preferredFont(forTextStyle: .body)
        errorLabel.adjustsFontForContentSizeCategory = true
        let button = UIButton(configuration: .borderedProminent(), primaryAction: UIAction(title: "Try again") { [weak self] _ in self?.load() })
        errorView.axis = .vertical
        errorView.spacing = 16
        errorView.alignment = .center
        errorView.addArrangedSubview(errorLabel)
        errorView.addArrangedSubview(button)
        errorView.addArrangedSubview(skipButton)
        errorView.isHidden = true
        errorView.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(errorView)
        NSLayoutConstraint.activate([
            errorView.centerXAnchor.constraint(equalTo: view.centerXAnchor),
            errorView.centerYAnchor.constraint(equalTo: view.centerYAnchor),
            errorView.widthAnchor.constraint(lessThanOrEqualTo: view.widthAnchor, constant: -48),
        ])
    }

    private func showError(_ message: String, skip: String? = nil) {
        errorLabel.text = message
        skipButton.configuration?.title = skip
        skipButton.isHidden = skip == nil
        errorView.isHidden = false
        // VoiceOver: only the message and its buttons, starting with the message
        webView.scrollView.accessibilityElementsHidden = true
        UIAccessibility.post(notification: .screenChanged, argument: errorLabel)
    }
}

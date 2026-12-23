import SafariServices
import UIKit
import WebKit

/// Hosts the Feed Me page bundled in the app (`AppScheme`, feedme-app://app/index.html): the web view, which pages
/// stay in it, and the page's `window.native` calls, checked here (`isFeedMe`) and answered by the bridge's handlers
/// (Bridge.swift). Pages from anywhere else open in a Safari sheet and never see the bridge. The app's lifecycle around
/// the page is AppLifecycle's, and the native video player is NativeVideo's.
final class WebViewController: UIViewController, BridgeHost, WKNavigationDelegate, WKUIDelegate, WKScriptMessageHandlerWithReply, WKDownloadDelegate {
    private var webView: WKWebView!
    private let video = NativeVideo()
    private let webPiP = WebPiP()
    private(set) var lifecycle: AppLifecycle! // the self-test calls its lifecycle steps
    private var bridge: Bridge!
    private let home: URL = {
        #if DEBUG
        // a launch argument (-FeedMeURL http://mac.local:8080/index.html) points a development build at a served copy
        if let s = UserDefaults.standard.string(forKey: "FeedMeURL"), let u = URL(string: s) { return u }
        #endif
        return AppScheme.home
    }()
    private var hasPage = false // a page has loaded at least once; later failures leave it on screen
    private var downloads: [ObjectIdentifier: URL] = [:]
    private var lastExternal: (URL, Date)?
    private let errorView = UIStackView()
    private var pageStyle: UIUserInterfaceStyle = .unspecified // the page's theme (bridge `theme`)

    override func loadView() {
        let config = WKWebViewConfiguration()
        config.allowsInlineMediaPlayback = true
        config.mediaTypesRequiringUserActionForPlayback = []
        // Picture in Picture for web video: WebKit takes the YouTube player (two frames down: yt.html, then YouTube's
        // own) into PiP by itself when the app leaves with it playing. WebPiP tells AppLifecycle it is in PiP, so
        // nothing suspends or pauses it there (#45's black window came from that; #78 had turned PiP off). Direct video
        // feeds have AVKit's own PiP, over the native player (NativeVideo).
        config.allowsPictureInPictureMediaPlayback = true
        config.applicationNameForUserAgent = "FeedMeApp/\(Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "0")"

        config.setURLSchemeHandler(ImageStore.shared, forURLScheme: ImageStore.scheme) // pictures saved for offline
        config.setURLSchemeHandler(AppScheme.shared, forURLScheme: AppScheme.scheme) // the page itself
        let uc = config.userContentController
        uc.addScriptMessageHandler(self, contentWorld: .page, name: "feedme")
        uc.addUserScript(Bridge.userScript())
        #if DEBUG
        if UserDefaults.standard.string(forKey: "FeedMeURL") != nil { Self.keepDevPageStorage(config.websiteDataStore) }
        #endif

        webView = WKWebView(frame: .zero, configuration: config)
        webPiP.attach(to: webView)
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

        video.presenter = self
        let emit: (String, [String: Any]) -> Void = { [weak self] event, data in self?.emit(event, data) }
        let hasPage: () -> Bool = { [weak self] in self?.hasPage ?? false }
        lifecycle = AppLifecycle(webView: webView, video: video, webPiP: webPiP, hasPage: hasPage, emit: emit)
        bridge = Bridge(host: self, video: video, lifecycle: lifecycle, pageURL: { [weak self] in self?.webView.url })
        Bridge.connectEvents(emit: emit, hasPage: hasPage)
    }

    #if DEBUG
    /// A served development copy of the page (-FeedMeURL, the self-tests' http://localhost page) is never tapped, so
    /// WebKit's tracking prevention (ITP) counts its site as one the user never interacted with, and on the app's first
    /// run of a new day it deletes that site's script-written storage: localStorage and IndexedDB, mid-test (the audio
    /// self-test's after-reload step then found the page back at its first launch). WebKit's testing switch turns ITP
    /// off for these runs. The bundled page (feedme-app://) is the one users get, and the one release builds load.
    private static func keepDevPageStorage(_ store: WKWebsiteDataStore) {
        let set = NSSelectorFromString("_setResourceLoadStatisticsEnabled:")
        if store.responds(to: set) {
            typealias Setter = @convention(c) (AnyObject, Selector, Bool) -> Void
            unsafeBitCast(store.method(for: set), to: Setter.self)(store, set, false)
        }
        let on = store.responds(to: NSSelectorFromString("_resourceLoadStatisticsEnabled"))
            ? (store.value(forKey: "_resourceLoadStatisticsEnabled") as? Bool ?? true) : true
        NSLog("SELFTEST tracking-prevention %@", on ? "FAILED still on: the page's storage can be deleted mid-test" : "off")
    }
    #endif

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
    func setPageStyle(_ style: UIUserInterfaceStyle) {
        pageStyle = style
        applyPageStyle()
    }

    private func applyPageStyle() {
        guard let w = view.window, w.overrideUserInterfaceStyle != pageStyle else { return }
        w.overrideUserInterfaceStyle = pageStyle
    }

    // MARK: loading (the bundled page)

    private func load() {
        errorView.isHidden = true
        webView.scrollView.accessibilityElementsHidden = false
        webView.load(URLRequest(url: home, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 12))
    }

    /// Reloads the page with the bridge built again (`Bridge.script`): `window.native` is fixed when the page loads, so
    /// a change to what it says (Home Assistant's address) needs a reload. The user scripts are the bridge and WebPiP's.
    func reloadWithFreshBridge() {
        let uc = webView.configuration.userContentController
        uc.removeAllUserScripts()
        uc.addUserScript(Bridge.userScript())
        webPiP.addScript(to: uc)
        webView.reload()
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
        bridge.dispatch(method, body["args"] as? [String: Any] ?? [:], replyHandler)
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

    func openExternal(_ url: URL) {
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

    func webView(_ webView: WKWebView, didCommit navigation: WKNavigation!) {
        lifecycle.pageCommitted()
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

    // MARK: <a download> (OPML export) → share sheet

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

    func download(_ download: WKDownload, didFailWithError error: Error, resumeData: Data?) {
        downloads[ObjectIdentifier(download)] = nil
        NSLog("FeedMe download failed: %@", error.localizedDescription)
    }

    func webViewWebContentProcessDidTerminate(_ webView: WKWebView) {
        StreamDoctor.shared.record("web", "content-process-terminated")
        hasPage = false // nothing on screen now
        lifecycle.pageTerminated()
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
        errorView.isHidden = true
        errorView.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(errorView)
        NSLayoutConstraint.activate([
            errorView.centerXAnchor.constraint(equalTo: view.centerXAnchor),
            errorView.centerYAnchor.constraint(equalTo: view.centerYAnchor),
            errorView.widthAnchor.constraint(lessThanOrEqualTo: view.widthAnchor, constant: -48),
        ])
    }

    private func showError(_ message: String) {
        errorLabel.text = message
        errorView.isHidden = false
        // VoiceOver: only the message and its buttons, starting with the message
        webView.scrollView.accessibilityElementsHidden = true
        UIAccessibility.post(notification: .screenChanged, argument: errorLabel)
    }
}

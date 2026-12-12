import SafariServices
import UIKit
import WebKit

/// Hosts the Feed Me page bundled in the app (`AppScheme`, feedme-app://app/index.html) and answers the page's
/// `window.native` calls. Pages from anywhere else open in a Safari sheet and never see the bridge.
final class WebViewController: UIViewController, WKNavigationDelegate, WKUIDelegate, WKScriptMessageHandlerWithReply, WKDownloadDelegate {
    private var webView: WKWebView!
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
        webView.isOpaque = false
        webView.backgroundColor = .systemBackground
        #if DEBUG
        webView.isInspectable = true
        #endif
        view = webView
        setUpErrorView()

        AudioEngine.shared.onEvent = { [weak self] type, state in self?.emit("audio", ["type": type].merging(state) { a, _ in a }) }
        Downloads.shared.onEvent = { [weak self] state in self?.emit("download", state) }
        _ = NetState.shared // start watching the network now, so the first answer isn't a guess
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        load()
    }

    // MARK: loading (the bundled page; the first time, after copying the data the HA-loaded app kept)

    private func load() {
        errorView.isHidden = true
        if AppScheme.isApp(home) && Migration.needed { return migrate() }
        webView.load(URLRequest(url: home, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 12))
    }

    private func migrate() {
        let m = Migration(in: view)
        let failed = { [weak self] in self?.showError("Feed Me couldn't move your feeds and settings to this version.", skip: "Continue without them") }
        var settled = false
        Task {
            do { _ = try await m.run(); settled = true; load() }
            catch { settled = true; NSLog("FeedMe migration failed: %@", error.localizedDescription); failed() }
        }
        // it takes about a second; don't leave an empty screen if WebKit never answers
        DispatchQueue.main.asyncAfter(deadline: .now() + 60) { if !settled { NSLog("FeedMe migration timed out"); failed() } }
    }

    static func bridgeScript() -> String {
        let url = Bundle.main.url(forResource: "bridge", withExtension: "js")!
        let info: [String: Any] = [
            "caps": ["audio", "fetch", "download", "net", "images", "auth"],
            "ha": HAAuth.shared.haURL ?? NSNull(), // Home Assistant's address, null until it's connected (Auth.swift)
            "bridge": 1,
            "app": Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "",
        ]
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
        func num(_ k: String) -> Double { (args[k] as? NSNumber)?.doubleValue ?? 0 }
        switch method {
        case "audio.load":
            guard let s = args["url"] as? String, let u = URL(string: s) else { return replyHandler(nil, "Bad URL") }
            // `dl` is the episode's download key (its article id), so a saved file is found even if the URL changed
            replyHandler(audio.load(url: u, key: args["dl"] as? String ?? s, gen: Int(num("gen")), at: num("at"), rate: Float(num("rate") > 0 ? num("rate") : 1),
                                    restore: args["restore"] as? Bool ?? false), nil)
        case "audio.sleep": audio.sleep(after: num("secs")); replyHandler(true, nil)
        case "audio.play": audio.play(); replyHandler(true, nil)
        case "audio.pause": audio.pause(); replyHandler(true, nil)
        case "audio.seek": audio.seek(to: num("t")); replyHandler(true, nil)
        case "audio.rate": audio.setRate(Float(num("r") > 0 ? num("r") : 1)); replyHandler(true, nil)
        case "audio.meta":
            audio.setMeta(title: args["title"] as? String ?? "", artist: args["artist"] as? String ?? "",
                          art: (args["art"] as? String).flatMap { $0.isEmpty ? nil : URL(string: $0, relativeTo: webView.url)?.absoluteString })
            replyHandler(true, nil)
        case "audio.unload": audio.unload(); replyHandler(true, nil)
        case "audio.state": replyHandler(audio.state(), nil)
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
        case "image.save":
            guard let s = args["url"] as? String, let u = URL(string: s), u.scheme?.hasPrefix("http") == true else { return replyHandler(nil, "Bad URL") }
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
        default: if !HAAuth.shared.handle(method, args, webView, replyHandler) { replyHandler(nil, "Unknown method \(method)") }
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
    private func staysInApp(_ url: URL) -> Bool {
        if AppScheme.isApp(home) { return AppScheme.isApp(url) || url.scheme == "about" }
        guard url.scheme == home.scheme, url.host == home.host, url.port == home.port else { return url.scheme == "about" }
        var dir = home.deletingLastPathComponent().path // a development copy: its folder ("/" for serve.py)
        if !dir.hasSuffix("/") { dir += "/" }
        return url.path.hasPrefix(dir)
    }

    func webView(_ webView: WKWebView, decidePolicyFor action: WKNavigationAction, decisionHandler: @escaping (WKNavigationActionPolicy) -> Void) {
        // <a download> (OPML export) becomes a file to share
        if action.shouldPerformDownload { return decisionHandler(.download) }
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
        guard url.scheme == "http" || url.scheme == "https" else {
            UIApplication.shared.open(url)
            return
        }
        let safari = SFSafariViewController(url: url)
        safari.dismissButtonStyle = .close
        (presentedViewController ?? self).present(safari, animated: true)
    }

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        hasPage = true
        errorView.isHidden = true
        #if DEBUG
        SelfTest.pageLoaded(webView)
        SelfTest.bundleCheck(webView)
        #endif
    }

    func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
        NSLog("FeedMe load failed: %@", error.localizedDescription)
        if (error as NSError).code == NSURLErrorCancelled { return }
        if hasPage { return } // keep what's on screen
        showError("Feed Me couldn't open.")
    }

    func webView(_ webView: WKWebView, decidePolicyFor response: WKNavigationResponse, decisionHandler: @escaping (WKNavigationResponsePolicy) -> Void) {
        decisionHandler(response.canShowMIMEType ? .allow : .download)
    }

    // MARK: downloads → share sheet

    func webView(_ webView: WKWebView, navigationAction: WKNavigationAction, didBecome download: WKDownload) { download.delegate = self }
    func webView(_ webView: WKWebView, navigationResponse: WKNavigationResponse, didBecome download: WKDownload) { download.delegate = self }

    func download(_ download: WKDownload, decideDestinationUsing response: URLResponse, suggestedFilename: String, completionHandler: @escaping (URL?) -> Void) {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let dest = dir.appendingPathComponent(suggestedFilename.isEmpty ? "download" : suggestedFilename)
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
        hasPage = false // nothing on screen now
        load()
    }

    // MARK: no page at all

    private let errorLabel = UILabel()
    private lazy var skipButton = UIButton(configuration: .bordered(), primaryAction: UIAction(title: "Continue") { [weak self] _ in
        Migration.markDone("skipped") // the old data stays where it is
        self?.load()
    })

    private func setUpErrorView() {
        errorLabel.numberOfLines = 0
        errorLabel.textAlignment = .center
        errorLabel.textColor = .secondaryLabel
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
    }
}

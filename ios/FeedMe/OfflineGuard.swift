import Foundation
import WebKit

/// The self-tests' "no internet" mode (#46), Debug builds only: with `FEEDME_OFFLINE=1` in the app's environment
/// (`SIMCTL_CHILD_FEEDME_OFFLINE=1` for `simctl launch`; the UI tests pass it in `launchEnvironment`) or the launch
/// argument `-FeedMeOffline YES`, the app reaches only loopback addresses (127.0.0.1, ::1, localhost and
/// `*.localhost`, where the self-tests' servers are). Everything else fails as if there were no network, and the
/// native refusals are logged as `SELFTEST offline-blocked <host>`, so a run shows what it would have reached.
///   - the web view: a content rule list blocks every load but loopback and the app's own schemes
///   - URLSession: the app's sessions get a URLProtocol that refuses (NativeFetch, Auth, URLSession.shared)
///   - AVPlayer and the background download session take no URLProtocol: their addresses are swapped for a closed
///     loopback port
/// In a Release build this is all compiled out (no-ops).
enum OfflineGuard {
    #if DEBUG
    static let on = ProcessInfo.processInfo.environment["FEEDME_OFFLINE"] == "1" || UserDefaults.standard.bool(forKey: "FeedMeOffline")
    /// Where a refused AVPlayer item or background download goes instead: nothing listens on the discard port.
    static let dead = URL(string: "http://127.0.0.1:9/offline-blocked")!

    /// True when `url` is a web address off this machine (and the mode is on); logs it.
    static func refuses(_ url: URL?) -> Bool {
        guard on, let url, url.isWebURL, !isLoopback(url) else { return false }
        NSLog("SELFTEST offline-blocked %@", url.host ?? "?")
        return true
    }

    static func isLoopback(_ url: URL) -> Bool {
        let h = (url.host ?? "").lowercased().trimmingCharacters(in: CharacterSet(charactersIn: "[]"))
        return h == "localhost" || h.hasSuffix(".localhost") || h == "::1" || h.hasPrefix("127.")
    }

    /// An address for AVPlayer or a background download: `url`, or `dead` when it's refused.
    static func url(_ url: URL) -> URL { refuses(url) ? dead : url }

    static func apply(_ c: URLSessionConfiguration) {
        guard on else { return }
        c.protocolClasses = [Refuse.self] + (c.protocolClasses ?? [])
    }

    /// URLSession.shared (the self-tests' own requests to their mocks).
    static func start() {
        guard on else { return }
        URLProtocol.registerClass(Refuse.self)
        NSLog("SELFTEST offline mode: only loopback addresses are reachable")
    }

    final class Refuse: URLProtocol {
        override class func canInit(with request: URLRequest) -> Bool {
            guard let u = request.url, u.isWebURL else { return false }
            return !OfflineGuard.isLoopback(u)
        }
        override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
        override func startLoading() {
            _ = OfflineGuard.refuses(request.url)
            client?.urlProtocol(self, didFailWithError: URLError(.notConnectedToInternet))
        }
        override func stopLoading() {}
    }

    /// The web view: compiles the rule list, adds it, then calls `ready` (at once when the mode is off).
    @MainActor static func block(_ web: WKWebView, then ready: @escaping () -> Void) {
        guard on else { return ready() }
        // content blockers' url-filter has no alternation: one rule per thing let through
        // (any scheme to loopback: Home Assistant's mock is reached over ws:// as well as http://)
        let allow = ["^[a-z]+://127\\.", "^[a-z]+://localhost[:/]", "^[a-z]+://[a-z0-9.-]*\\.localhost[:/]", "^[a-z]+://\\[::1\\]",
                     "^feedme-app:", "^feedme-img:", "^about:", "^data:", "^blob:"]
        let rules = [["trigger": ["url-filter": ".*"], "action": ["type": "block"]]]
            + allow.map { ["trigger": ["url-filter": $0], "action": ["type": "ignore-previous-rules"]] }
        let json = String(data: try! JSONSerialization.data(withJSONObject: rules), encoding: .utf8)!
        WKContentRuleListStore.default().compileContentRuleList(forIdentifier: "FeedMeOffline", encodedContentRuleList: json) { list, error in
            if let list { web.configuration.userContentController.add(list) }
            else { NSLog("SELFTEST offline FAILED: the web view's rule list didn't compile: %@", String(describing: error)) }
            ready()
        }
    }
    #else
    @inline(__always) static func url(_ url: URL) -> URL { url }
    @inline(__always) static func apply(_ c: URLSessionConfiguration) {}
    #endif
}

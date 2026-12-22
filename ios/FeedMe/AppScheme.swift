import Security
import UniformTypeIdentifiers
import WebKit

/// Serves the Feed Me page from the app bundle at `feedme-app://app/…`, so the app starts with no Home Assistant and
/// never runs code it downloaded. The files are copied from the repo root into `FeedMe.app/web/` at build time
/// (the "Bundle web page" build phase), which also stamps the version meta. The page keeps its localStorage and
/// IndexedDB under this origin (`feedme-app://app`); `Migration` copies the older HA-origin data over once.
final class AppScheme: NSObject, WKURLSchemeHandler {
    static let shared = AppScheme()
    static let scheme = "feedme-app" // distinct from feedme:// (sign-in callback) and feedme-img:// (ImageStore)
    static let host = "app"
    static let home = URL(string: "\(scheme)://\(host)/index.html")!
    /// An empty page in this origin: the migration writes the copied data from here.
    static let blank = URL(string: "\(scheme)://\(host)/__blank.html")!

    private let root = Bundle.main.resourceURL!.appendingPathComponent("web", isDirectory: true).standardizedFileURL

    static func isApp(_ url: URL) -> Bool { url.scheme == scheme && url.host == host }

    func webView(_ webView: WKWebView, start task: any WKURLSchemeTask) {
        guard let url = task.request.url, Self.isApp(url) else { return task.didFailWithError(URLError(.badURL)) }
        if url.path == Self.blank.path { return respond(task, url, 200, "text/html", Data("<!doctype html><title></title>".utf8)) }
        let rel = url.path.isEmpty || url.path == "/" ? "index.html" : String(url.path.dropFirst())
        let file = root.appendingPathComponent(rel).standardizedFileURL
        guard file.path.hasPrefix(root.path + "/"), var data = try? Data(contentsOf: file) else {
            return respond(task, url, 404, "text/plain", Data("Not found".utf8))
        }
        let mime = UTType(filenameExtension: file.pathExtension)?.preferredMIMEType ?? "application/octet-stream"
        var extra: [String: String] = ["X-Content-Type-Options": "nosniff"]
        if file == root.appendingPathComponent("index.html"), let html = String(data: data, encoding: .utf8) {
            let nonce = Self.randomNonce()
            // every script of the page, inline or its own files (<script src="core.js"> …), runs by this nonce alone:
            // script-src has no 'self' (check-release.sh)
            data = Data(html.replacingOccurrences(of: "<script>", with: "<script nonce=\"\(nonce)\">")
                .replacingOccurrences(of: "<script src=", with: "<script nonce=\"\(nonce)\" src=").utf8)
            extra["Content-Security-Policy"] = Self.csp(nonce: nonce)
        }
        respond(task, url, 200, mime, data, extra: extra)
    }

    func webView(_ webView: WKWebView, stop task: any WKURLSchemeTask) {}

    private func respond(_ task: any WKURLSchemeTask, _ url: URL, _ status: Int, _ mime: String, _ data: Data, extra: [String: String] = [:]) {
        let text = mime.hasPrefix("text/") || mime.hasSuffix("json") || mime.hasSuffix("javascript")
        var headers = ["Content-Type": mime + (text ? "; charset=utf-8" : ""), "Content-Length": String(data.count), "Cache-Control": "no-cache"]
        for (k, v) in extra { headers[k] = v }
        task.didReceive(HTTPURLResponse(url: url, statusCode: status, httpVersion: "HTTP/1.1", headerFields: headers)!)
        task.didReceive(data)
        task.didFinish()
    }

    private static func randomNonce() -> String {
        var bytes = [UInt8](repeating: 0, count: 16)
        _ = SecRandomCopyBytes(kSecRandomDefault, bytes.count, &bytes)
        return Data(bytes).base64EncodedString()
    }

    /// Strict CSP for the bundled page: only the app's own nonced scripts can run; connect-src allows only the
    /// user's configured Home Assistant WebSocket (when connected); frames allow only the supported video/audio embeds.
    private static func csp(nonce: String) -> String {
        var connect = ["'self'"]
        if let ha = UserDefaults.standard.string(forKey: "haURL"),
           let c = URLComponents(string: ha),
           let scheme = c.scheme?.lowercased(), scheme == "https" || scheme == "http",
           let host = c.host?.lowercased(), !host.isEmpty,
           host.unicodeScalars.allSatisfy({ CharacterSet(charactersIn: "abcdefghijklmnopqrstuvwxyz0123456789.-:").contains($0) }) {
            let wsScheme = scheme == "https" ? "wss" : "ws"
            let h = host.contains(":") ? "[\(host)]" : host
            connect.append("\(wsScheme)://\(h)" + (c.port.map { ":\($0)" } ?? ""))
        }
        var frames = [
            "https://paulgibeault.github.io",
            "https://www.youtube-nocookie.com",
            "https://player.vimeo.com",
            "https://w.soundcloud.com",
            "https://open.spotify.com",
            "https://player.twitch.tv",
        ]
        var img = "'self' feedme-img: https: data:"
        var media = "'self' https: blob:"
        #if DEBUG
        // Local fixture servers (selftest, store-shots, -ytWrapper) serve over http on localhost/127.0.0.1.
        img += " http:"
        media += " http:"
        if let raw = UserDefaults.standard.string(forKey: "ytWrapper"), let u = URL(string: raw),
           let scheme = u.scheme, let host = u.host {
            frames.append("\(scheme)://\(host)" + (u.port.map { ":\($0)" } ?? ""))
        }
        #endif
        return [
            "default-src 'self'",
            "script-src 'nonce-\(nonce)'",
            "style-src 'self' 'unsafe-inline'",
            "img-src \(img)",
            "media-src \(media)",
            "frame-src \(frames.joined(separator: " "))",
            "connect-src \(connect.joined(separator: " "))",
            "object-src 'none'",
            "base-uri 'none'",
            "form-action 'none'",
            "frame-ancestors 'none'",
        ].joined(separator: "; ")
    }
}

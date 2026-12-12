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
        guard file.path.hasPrefix(root.path + "/"), let data = try? Data(contentsOf: file) else {
            return respond(task, url, 404, "text/plain", Data("Not found".utf8))
        }
        let mime = UTType(filenameExtension: file.pathExtension)?.preferredMIMEType ?? "application/octet-stream"
        respond(task, url, 200, file.pathExtension == "webmanifest" ? "application/manifest+json" : mime, data)
    }

    func webView(_ webView: WKWebView, stop task: any WKURLSchemeTask) {}

    private func respond(_ task: any WKURLSchemeTask, _ url: URL, _ status: Int, _ mime: String, _ data: Data) {
        let text = mime.hasPrefix("text/") || mime.hasSuffix("json") || mime.hasSuffix("javascript")
        let headers = ["Content-Type": mime + (text ? "; charset=utf-8" : ""), "Content-Length": String(data.count), "Cache-Control": "no-cache"]
        task.didReceive(HTTPURLResponse(url: url, statusCode: status, httpVersion: "HTTP/1.1", headerFields: headers)!)
        task.didReceive(data)
        task.didFinish()
    }
}

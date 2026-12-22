import Foundation

/// Fetches feeds and article pages for the page. A web page can't read most sites (CORS), which is why the web app
/// goes through the proxy on Home Assistant; the app can read them directly, so feeds refresh away from home too.
/// Like the proxy: no cookies or credentials are sent, redirects are followed, and the body comes back as text.
enum NativeFetch {
    static let userAgent = "Mozilla/5.0 (compatible; FeedMe/1.0; +RSS reader)"

    private static let session: URLSession = {
        let c = URLSessionConfiguration.ephemeral // no cookies, no shared cache
        c.httpShouldSetCookies = false
        c.httpCookieAcceptPolicy = .never
        c.urlCache = nil
        c.httpAdditionalHeaders = [
            "User-Agent": userAgent,
            "Accept": "application/rss+xml, application/atom+xml, application/feed+json, application/xml;q=0.9, text/xml;q=0.9, text/html;q=0.8, */*;q=0.5",
        ]
        c.requestCachePolicy = .reloadIgnoringLocalCacheData
        c.waitsForConnectivity = false
        OfflineGuard.apply(c) // the self-tests' no-internet mode (Debug)
        return URLSession(configuration: c)
    }()

    /// Shared ephemeral, cookie-less session for images, icons and episode artwork (no shared URLCache or cookies).
    static let mediaSession: URLSession = {
        let c = URLSessionConfiguration.ephemeral
        c.httpShouldSetCookies = false
        c.httpCookieAcceptPolicy = .never
        c.urlCache = nil
        c.httpAdditionalHeaders = ["User-Agent": userAgent]
        c.requestCachePolicy = .reloadIgnoringLocalCacheData
        c.waitsForConnectivity = false
        OfflineGuard.apply(c) // the self-tests' no-internet mode (Debug)
        return URLSession(configuration: c)
    }()

    static let maxBytes = 15 * 1024 * 1024

    /// → ["status": Int, "url": final URL, "text": body], or with `binary` ["status", "url", "mime", "base64"]
    /// (images saved into articles for offline reading).
    /// An `http://` address is fetched over https (see HTTPS.swift); "url" in the answer is where it really came from.
    static func fetch(_ original: URL, timeout: Double, binary: Bool = false) async throws -> [String: Any] {
        guard original.isWebURL else { throw FetchError("Only web addresses") }
        let url = original.upgradedToHTTPS
        var req = URLRequest(url: url, timeoutInterval: min(max(timeout, 3), 60))
        req.httpShouldHandleCookies = false
        let data: Data, response: URLResponse
        // at most maxBytes, refused as it arrives (LimitedDownload.swift): a 500 MB video at a feed's address isn't read
        do { (data, response) = try await session.limitedData(for: req, max: maxBytes, delegate: UpgradeRedirects.shared) }
        catch { throw HTTPSOnly.explain(error, upgraded: url != original) }
        guard let http = response as? HTTPURLResponse else { throw FetchError("Not a web response") }
        let final = http.url?.absoluteString ?? url.absoluteString
        if binary {
            return ["status": http.statusCode, "url": final, "mime": http.mimeType ?? "", "base64": data.base64EncodedString()]
        }
        return ["status": http.statusCode, "url": final, "text": decode(data, http)]
    }

    /// UTF-8 when the bytes are valid UTF-8 (servers often name the wrong charset, and the page's fetch().text()
    /// always reads UTF-8), else the charset the server names, else UTF-8 with replacements.
    private static func decode(_ data: Data, _ r: HTTPURLResponse) -> String {
        if let s = String(data: data, encoding: .utf8) { return s }
        if let name = r.textEncodingName {
            let cf = CFStringConvertIANACharSetNameToEncoding(name as CFString)
            if cf != kCFStringEncodingInvalidId {
                let enc = String.Encoding(rawValue: CFStringConvertEncodingToNSStringEncoding(cf))
                if let s = String(data: data, encoding: enc) { return s }
            }
        }
        return String(decoding: data, as: UTF8.self)
    }

    struct FetchError: LocalizedError {
        let errorDescription: String?
        init(_ m: String) { errorDescription = m }
    }
}

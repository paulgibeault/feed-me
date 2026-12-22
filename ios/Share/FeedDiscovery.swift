import Foundation
import ImageIO
import UIKit

/// The "Add to Feed Me" share extension's preview: cookie-less and https-only, one bounded fetch of the shared link.
/// It shows what was shared (a feed's own title, or the page's title and picture) and offers the feeds a page
/// advertises with `<link rel="alternate">`. Finding the feed itself is the page's job: Feed Me's Add runs its full
/// discovery (Apple Podcasts, YouTube, Substack, Reddit, GitHub, common paths) on the link when it opens (#50), so none
/// of that is repeated here.
enum FeedDiscovery {
    enum Kind: String, Sendable {
        case articles, podcast, youtube

        var label: String {
            switch self {
            case .articles: "Articles"
            case .podcast: "Podcast"
            case .youtube: "YouTube"
            }
        }

        var symbol: String {
            switch self {
            case .articles: "doc.text"
            case .podcast: "headphones"
            case .youtube: "play.rectangle.fill"
            }
        }

        var defaultFolderHint: String {
            switch self {
            case .articles: ""
            case .podcast: "Podcasts"
            case .youtube: "Videos"
            }
        }
    }

    struct Candidate: Identifiable, Hashable, Sendable {
        var id: String { feedURL.absoluteString }
        let feedURL: URL
        let title: String
        let subtitle: String
        let kind: Kind
        let itemCount: Int
        let artworkURL: URL?
        /// A feed (the link itself, or one its page names); false for a page Feed Me resolves when it opens.
        var resolved = true
    }

    private final class RedirectUpgrader: NSObject, URLSessionTaskDelegate, @unchecked Sendable {
        static let shared = RedirectUpgrader()
        func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                        newRequest request: URLRequest) async -> URLRequest? {
            guard let u = request.url, let upgraded = u.secureWebURL else { return nil }
            if upgraded == u { return request }
            var r = request
            r.url = upgraded
            return r
        }
    }

    private static let session: URLSession = {
        let c = URLSessionConfiguration.ephemeral
        c.httpShouldSetCookies = false
        c.httpCookieAcceptPolicy = .never
        c.urlCache = nil
        c.timeoutIntervalForRequest = 8
        c.timeoutIntervalForResource = 12
        c.httpAdditionalHeaders = [
            "User-Agent": "Mozilla/5.0 (compatible; FeedMe/1.0; +RSS reader)",
            "Accept": "application/rss+xml, application/atom+xml, application/feed+json, application/xml;q=0.9, text/xml;q=0.9, text/html;q=0.8, */*;q=0.5",
        ]
        c.requestCachePolicy = .reloadIgnoringLocalCacheData
        c.waitsForConnectivity = false
        return URLSession(configuration: c)
    }()

    private static let maxTextBytes = 1_500_000
    private static let maxArtworkBytes = 2 * 1024 * 1024

    /// What the shared link is: the feed it is, else the feeds its page names, else the page itself (the link is
    /// handed over as it is). Empty if it couldn't be fetched (offline, not a page): Add still hands the link over.
    static func discover(_ rawURL: URL) async -> [Candidate] {
        guard let url = rawURL.secureWebURL, let (text, finalURL) = await fetchText(url) else { return [] }
        if let direct = parseFeedSummary(text, feedURL: finalURL) { return [direct] }

        // a page: what its <head> says (a page cut at the size limit still has it)
        let head = text.range(of: "</head>", options: .caseInsensitive).map { String(text[..<$0.lowerBound]) } ?? text
        let page = pagePreview(head, url: url, finalURL: finalURL)
        let alts = dedupeAlternateLinks(extractAlternateFeeds(from: head, baseURL: finalURL))
            .filter { cleanHost(finalURL) != "youtube.com" || cleanHost($0.url) == "youtube.com" }
        guard let first = alts.first else { return [page] }
        let firstKind = page.kind == .articles ? guessKind(first.url, hint: first.title) : page.kind
        return [Candidate(feedURL: first.url, title: page.title, subtitle: page.subtitle, kind: firstKind, itemCount: 0, artworkURL: page.artworkURL)]
            + alts.dropFirst().prefix(4).map { alt in
                Candidate(feedURL: alt.url, title: alt.title.isEmpty ? (alt.url.host() ?? alt.url.absoluteString) : alt.title,
                          subtitle: alt.url.host() ?? "", kind: guessKind(alt.url, hint: alt.title), itemCount: 0, artworkURL: nil)
            }
    }

    /// The page's own title, site and picture (Open Graph, else `<title>`); its link is what Add hands over.
    private static func pagePreview(_ head: String, url: URL, finalURL: URL) -> Candidate {
        let metas = matches(head, #"<meta\b[^>]*>"#)
        func meta(_ key: String) -> String? {
            for tag in metas {
                let name = (attr("property", in: tag) ?? attr("name", in: tag))?.lowercased()
                if name == key, let v = attr("content", in: tag).map(decodeEntities), !v.isEmpty { return v }
            }
            return nil
        }
        let host = cleanHost(finalURL)
        let kind: Kind = host == "youtube.com" || host == "youtu.be" ? .youtube
            : host == "podcasts.apple.com" || host == "itunes.apple.com" ? .podcast : .articles
        let title = meta("og:title") ?? firstMatch(head, #"<title(?:\s[^>]*?)?>([\s\S]*?)</title>"#).map(decodeEntities) ?? ""
        let p = url.path
        let video = kind == .youtube && (p.hasPrefix("/watch") || p.hasPrefix("/shorts/") || p.hasPrefix("/live/") || cleanHost(url) == "youtu.be")
        let site = video ? "Feed Me adds this video's channel" : meta("og:site_name") ?? (finalURL.host() ?? "")
        let art = (meta("og:image") ?? meta("twitter:image")).flatMap { URL(string: $0, relativeTo: finalURL)?.absoluteURL.secureWebURL }
        return Candidate(feedURL: url, title: title.isEmpty ? (finalURL.host() ?? url.absoluteString) : stripHTML(title), subtitle: site,
                         kind: kind, itemCount: 0, artworkURL: art, resolved: false)
    }

    /// Streams & downsamples artwork to a small thumbnail (≤160 px) so hostile or huge PNGs can never OOM the extension.
    static func fetchArtworkImage(_ url: URL) async -> UIImage? {
        guard let secure = url.secureWebURL,
              let (data, _) = await fetchBounded(secure, maxBytes: maxArtworkBytes, allowBinary: true) else { return nil }
        guard let src = CGImageSourceCreateWithData(data as CFData, nil) else { return nil }
        let opts: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceShouldCacheImmediately: true,
            kCGImageSourceThumbnailMaxPixelSize: 160,
        ]
        guard let cg = CGImageSourceCreateThumbnailAtIndex(src, 0, opts as CFDictionary) else { return nil }
        return UIImage(cgImage: cg)
    }

    static func normalizedURLString(_ raw: String) -> String {
        var s = raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !s.isEmpty else { return "" }
        s = s.replacingOccurrences(of: #"^https?://(www\.)?"#, with: "", options: .regularExpression)
        while s.hasSuffix("/") { s.removeLast() }
        return s
    }

    // MARK: - Streaming HTTP & Feed Parsing

    /// A page or feed, at most `maxTextBytes`: a larger one (a YouTube channel page) is cut there, not refused (#50).
    private static func fetchText(_ rawURL: URL) async -> (String, URL)? {
        guard let url = rawURL.secureWebURL,
              let (data, http) = await fetchBounded(url, maxBytes: maxTextBytes, allowBinary: false) else { return nil }
        let text = decodeText(data, http)
        let finalURL = http.url.flatMap(\.secureWebURL) ?? url
        return (text, finalURL)
    }

    /// Streams response bytes up to `maxBytes`, refusing obviously non-text media (e.g. shared MP3/MP4/PDF links), so
    /// the share extension never runs out of memory. Text past the limit is cut (`truncate`); a picture is refused.
    private static func fetchBounded(_ url: URL, maxBytes: Int, allowBinary: Bool) async -> (Data, HTTPURLResponse)? {
        var req = URLRequest(url: url)
        req.httpShouldHandleCookies = false
        // the shared size-limited download (Shared/LimitedDownload.swift); refused before the body when the headers say no
        guard let (data, resp) = try? await session.limitedData(for: req, max: maxBytes, truncate: !allowBinary,
                                                                delegate: RedirectUpgrader.shared, check: { r in
            guard let http = r as? HTTPURLResponse, (200..<300).contains(http.statusCode) else { throw URLError(.badServerResponse) }
            if !allowBinary, let mime = http.mimeType?.lowercased() {
                let blocked = mime.hasPrefix("audio/") || mime.hasPrefix("video/") || mime.hasPrefix("image/")
                    || mime == "application/pdf" || mime == "application/octet-stream" || mime == "application/zip"
                if blocked { throw URLError(.cannotDecodeContentData) } // not a page or a feed
            }
        }), let http = resp as? HTTPURLResponse else { return nil }
        return (data, http)
    }

    private static func decodeText(_ data: Data, _ r: HTTPURLResponse) -> String {
        // (a page cut at the limit may end inside a UTF-8 sequence: up to 3 bytes of it)
        for cut in 0...min(3, data.count) { if let s = String(data: data.dropLast(cut), encoding: .utf8) { return s } }
        if let name = r.textEncodingName {
            let cf = CFStringConvertIANACharSetNameToEncoding(name as CFString)
            if cf != kCFStringEncodingInvalidId {
                let enc = String.Encoding(rawValue: CFStringConvertEncodingToNSStringEncoding(cf))
                if let s = String(data: data, encoding: enc) { return s }
            }
        }
        if let s = String(data: data, encoding: .windowsCP1252) { return s }
        return String(decoding: data, as: UTF8.self)
    }

    private static func parseFeedSummary(_ text: String, feedURL: URL) -> Candidate? {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        // JSON Feed
        if trimmed.hasPrefix("{"),
           let data = trimmed.data(using: .utf8),
           let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
           let version = obj["version"] as? String, version.contains("jsonfeed.org") {
            let title = (obj["title"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)
            let desc = (obj["description"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            let items = obj["items"] as? [[String: Any]] ?? []
            let iconStr = (obj["icon"] as? String) ?? (obj["favicon"] as? String)
            let art = iconStr.flatMap(URL.init(string:)).flatMap(\.secureWebURL)
            return Candidate(
                feedURL: feedURL,
                title: (title?.isEmpty == false ? title! : (feedURL.host() ?? feedURL.absoluteString)),
                subtitle: desc.isEmpty ? (feedURL.host() ?? "") : desc,
                kind: .articles,
                itemCount: items.count,
                artworkURL: art
            )
        }

        // Strict RSS / Atom XML check in the preamble only (reject HTML documents and custom elements like <feed-list>)
        let preamble = String(trimmed.prefix(1024))
        if preamble.range(of: #"<!doctype\s+html|<html[\s>]"#, options: [.regularExpression, .caseInsensitive]) != nil {
            return nil
        }
        guard preamble.range(of: #"<(?:rss|feed|rdf:RDF)(?:[\s>]|$)"#, options: [.regularExpression, .caseInsensitive]) != nil else {
            return nil
        }

        // Extract header before first <item> or <entry> so we read feed metadata, not item #1's
        let headEnd = trimmed.range(of: #"<(?:item|entry)[\s>]"#, options: [.regularExpression, .caseInsensitive])?.lowerBound ?? trimmed.endIndex
        let header = String(trimmed[..<headEnd])

        let title = decodeEntities(firstMatch(header, #"<title(?:\s[^>]*?)?(?<!/)>([\s\S]*?)</title>"#) ?? "")
        let descRaw = firstMatch(header, #"<(subtitle|description|itunes:summary)(?:\s[^>]*?)?(?<!/)>([\s\S]*?)</\1>"#, group: 2)
            ?? firstMatch(header, #"<itunes:author(?:\s[^>]*?)?(?<!/)>([\s\S]*?)</itunes:author>"#)
            ?? ""
        let desc = decodeEntities(descRaw)
        let artRaw = firstMatch(header, #"<itunes:image[^>]*\bhref=["']([^"']+)["']"#)
            ?? firstMatch(header, #"<image[^>]*>[\s\S]*?<url(?:\s[^>]*?)?(?<!/)>([\s\S]*?)</url>"#)
            ?? firstMatch(header, #"<logo(?:\s[^>]*?)?(?<!/)>([\s\S]*?)</logo>"#)
        let artURL = artRaw.map(decodeEntities).flatMap(URL.init(string:)).flatMap(\.secureWebURL)

        let itemCount = countMatches(trimmed, #"<(?:item|entry)(?:\s|>)"#)
        let isYouTube = cleanHost(feedURL) == "youtube.com"
        let hasAudio = trimmed.range(of: #"<enclosure[^>]*\btype=["']audio/"#, options: [.regularExpression, .caseInsensitive]) != nil
            || (header.range(of: #"itunes:"#, options: .caseInsensitive) != nil && trimmed.range(of: #"<enclosure\b"#, options: .caseInsensitive) != nil)
        let kind: Kind = isYouTube ? .youtube : hasAudio ? .podcast : .articles

        let cleanTitle = title.isEmpty ? (feedURL.host() ?? feedURL.absoluteString) : title
        let cleanSub = stripHTML(desc).isEmpty ? (feedURL.host() ?? "") : stripHTML(desc)
        return Candidate(feedURL: feedURL, title: cleanTitle, subtitle: cleanSub, kind: kind, itemCount: itemCount, artworkURL: artURL)
    }

    private struct AltLink { let url: URL; let title: String }

    /// Strict feed MIME matcher: accepts RSS, Atom, RDF, JSON Feed, and plain XML; rejects `text/xml+oembed`, `xhtml+xml`, `opensearchdescription+xml`.
    private static func isFeedMimeType(_ raw: String) -> Bool {
        let base = raw.split(separator: ";", maxSplits: 1).first?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() ?? ""
        switch base {
        case "application/rss+xml", "application/atom+xml", "application/rdf+xml",
             "application/feed+json", "application/json",
             "application/xml", "text/xml":
            return true
        default:
            return false
        }
    }

    private static func extractAlternateFeeds(from html: String, baseURL: URL) -> [AltLink] {
        guard let re = try? NSRegularExpression(pattern: #"<link\b[^>]*>"#, options: [.caseInsensitive]) else { return [] }
        let ns = html as NSString
        let matches = re.matches(in: html, range: NSRange(location: 0, length: ns.length))
        var out: [AltLink] = []
        var seen = Set<String>()
        for m in matches {
            let tag = ns.substring(with: m.range)
            guard let rel = attr("rel", in: tag), rel.lowercased().split(whereSeparator: \.isWhitespace).contains("alternate") else { continue }
            guard let type = attr("type", in: tag), isFeedMimeType(type) else { continue }
            guard let href = attr("href", in: tag),
                  let resolved = URL(string: decodeEntities(href), relativeTo: baseURL)?.absoluteURL,
                  let secure = resolved.secureWebURL else { continue }
            // Never let a public web page point feed discovery at local/LAN hosts
            if !baseURL.isLocalNetwork && secure.isLocalNetwork { continue }
            let key = normalizedURLString(secure.absoluteString)
            guard !key.isEmpty, seen.insert(key).inserted else { continue }
            let title = decodeEntities(attr("title", in: tag) ?? "")
            out.append(AltLink(url: secure, title: title))
        }
        let primary = out.filter { !$0.url.path.lowercased().contains("comments/feed") && $0.title.range(of: #"\bcomments?\b"#, options: [.regularExpression, .caseInsensitive]) == nil }
        return primary.isEmpty ? out : primary
    }

    private static func dedupeAlternateLinks(_ list: [AltLink]) -> [AltLink] {
        guard list.count > 1 else { return list }
        let stripFmt: (String) -> String = { s in
            s.lowercased()
                .replacingOccurrences(of: #"\b(rss|atom|xml|json|feed|2\.0|1\.0)\b"#, with: "", options: .regularExpression)
                .replacingOccurrences(of: #"[^a-z0-9]+"#, with: " ", options: .regularExpression)
                .trimmingCharacters(in: .whitespaces)
        }
        let distinctTitles = Set(list.map { stripFmt($0.title) }.filter { !$0.isEmpty })
        if distinctTitles.count <= 1 && list.count <= 2 { return [list[0]] }
        return list
    }

    private static func guessKind(_ url: URL, hint: String) -> Kind {
        let s = (url.absoluteString + " " + hint).lowercased()
        if s.contains("youtube.com") { return .youtube }
        if s.contains("podcast") { return .podcast }
        return .articles
    }

    private static func cleanHost(_ url: URL) -> String {
        (url.host() ?? "").lowercased().replacingOccurrences(of: #"^(www|m|music|old)\."#, with: "", options: .regularExpression)
    }

    private static func attr(_ name: String, in tag: String) -> String? {
        let pattern = #"\b"# + name + #"\s*=\s*(?:"([^"]*)"|'([^']*)'|([^\s>]+))"#
        guard let re = try? NSRegularExpression(pattern: pattern, options: [.caseInsensitive]),
              let m = re.firstMatch(in: tag, range: NSRange(tag.startIndex..., in: tag)) else { return nil }
        for i in 1...3 {
            let r = m.range(at: i)
            if r.location != NSNotFound, let swiftR = Range(r, in: tag) { return String(tag[swiftR]) }
        }
        return nil
    }

    private static func firstMatch(_ s: String, _ pattern: String, group: Int = 1) -> String? {
        guard let re = try? NSRegularExpression(pattern: pattern, options: [.caseInsensitive]),
              let m = re.firstMatch(in: s, range: NSRange(s.startIndex..., in: s)),
              m.numberOfRanges > group,
              let r = Range(m.range(at: group), in: s) else { return nil }
        return String(s[r])
    }

    private static func matches(_ s: String, _ pattern: String) -> [String] {
        guard let re = try? NSRegularExpression(pattern: pattern, options: [.caseInsensitive]) else { return [] }
        return re.matches(in: s, range: NSRange(s.startIndex..., in: s)).compactMap { Range($0.range, in: s).map { String(s[$0]) } }
    }

    private static func countMatches(_ s: String, _ pattern: String) -> Int {
        guard let re = try? NSRegularExpression(pattern: pattern, options: [.caseInsensitive]) else { return 0 }
        return re.numberOfMatches(in: s, range: NSRange(s.startIndex..., in: s))
    }

    private static func decodeEntities(_ raw: String) -> String {
        var s = raw.replacingOccurrences(of: #"<!\[CDATA\[([\s\S]*?)\]\]>"#, with: "$1", options: .regularExpression)
        let map = [("&amp;", "&"), ("&lt;", "<"), ("&gt;", ">"), ("&quot;", "\""), ("&#39;", "'"), ("&apos;", "'"), ("&#x27;", "'"), ("&nbsp;", " ")]
        for (k, v) in map { s = s.replacingOccurrences(of: k, with: v) }
        // Decode decimal (&#8217;, &#038;) and hex (&#x2019;) numeric character references
        if let re = try? NSRegularExpression(pattern: #"&#(x[0-9a-fA-F]+|\d+);"#) {
            let ns = s as NSString
            let matches = re.matches(in: s, range: NSRange(location: 0, length: ns.length)).reversed()
            var out = s
            for m in matches {
                guard let fullR = Range(m.range, in: out), let numR = Range(m.range(at: 1), in: out) else { continue }
                let token = String(out[numR])
                let code: UInt32? = token.hasPrefix("x") || token.hasPrefix("X")
                    ? UInt32(token.dropFirst(), radix: 16)
                    : UInt32(token, radix: 10)
                if let code, let scalar = UnicodeScalar(code) {
                    out.replaceSubrange(fullR, with: String(scalar))
                }
            }
            s = out
        }
        return s.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private static func stripHTML(_ s: String) -> String {
        s.replacingOccurrences(of: #"<[^>]+>"#, with: " ", options: .regularExpression)
            .replacingOccurrences(of: #"\s+"#, with: " ", options: .regularExpression)
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }
}

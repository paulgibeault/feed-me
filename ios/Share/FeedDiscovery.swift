import Darwin
import Foundation
import ImageIO
import UIKit

/// Lightweight, cookie-less, HTTPS-only feed discovery for the "Add to Feed Me" share extension.
/// Uses only the public endpoints documented in docs/ethos.md: direct publisher feeds/pages,
/// Apple's public iTunes lookup API (for Apple Podcasts links), and YouTube's official public oEmbed API
/// plus standard `<link rel="alternate">` feed autodiscovery.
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
    }

    private final class RedirectUpgrader: NSObject, URLSessionTaskDelegate, @unchecked Sendable {
        static let shared = RedirectUpgrader()
        func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                        newRequest request: URLRequest) async -> URLRequest? {
            guard let u = request.url, let upgraded = FeedDiscovery.upgradeHTTPS(u) else { return nil }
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

    /// Discovers one or more feeds from a shared URL. Returns empty if offline or no feed found.
    static func discover(_ rawURL: URL) async -> [Candidate] {
        guard let url = upgradeHTTPS(rawURL) else { return [] }
        let host = cleanHost(url)
        let path = url.path

        // 1. Apple Podcasts (never fall through to scraping podcasts.apple.com)
        if host == "podcasts.apple.com" || host == "itunes.apple.com" {
            if let c = await resolveApplePodcast(url) { return [c] }
            return []
        }

        // 2. YouTube (channel, playlist, @handle, video, shorts, live, youtu.be)
        if host == "youtube.com" || host == "youtu.be" {
            if let c = await resolveYouTube(url, host: host) { return [c] }
            return []
        }

        // 3. Substack
        if host == "substack.com" || host == "open.substack.com" {
            if let slug = firstMatch(path, #"^/pub/([\w-]+)"#),
               let feedURL = URL(string: "https://\(slug).substack.com/feed") {
                if let c = await fetchAndParseFeed(feedURL) { return [c] }
                return [Candidate(feedURL: feedURL, title: slug, subtitle: "\(slug).substack.com", kind: .articles, itemCount: 0, artworkURL: nil)]
            }
        } else if let slug = firstMatch(host, #"^([\w-]+)\.substack\.com$"#), path != "/feed",
                  let feedURL = URL(string: "https://\(slug).substack.com/feed") {
            if let c = await fetchAndParseFeed(feedURL) { return [c] }
        }

        // 4. Reddit subreddit
        if host == "reddit.com", let sub = firstMatch(path, #"^/r/([\w-]+)/?$"#),
           let feedURL = URL(string: "https://www.reddit.com/r/\(sub)/.rss") {
            if let c = await fetchAndParseFeed(feedURL) { return [c] }
        }

        // 5. GitHub repository releases
        if host == "github.com",
           let m = matchGroups(path, #"^/([\w.-]+)/([\w.-]+)(?:/releases)?/?$"#), m.count >= 2 {
            let skip: Set<String> = ["topics", "orgs", "sponsors", "features", "marketplace", "explore", "settings", "notifications"]
            if !skip.contains(m[0].lowercased()),
               let feedURL = URL(string: "https://github.com/\(m[0])/\(m[1])/releases.atom"),
               let c = await fetchAndParseFeed(feedURL) {
                return [c]
            }
        }

        // 6. Direct fetch: either already a feed or an HTML page advertising <link rel="alternate">
        guard let (text, finalURL) = await fetchText(url) else { return [] }
        if let direct = parseFeedSummary(text, feedURL: finalURL) {
            return [direct]
        }

        // 7. HTML autodiscovery (<link rel="alternate">), deduplicated before replacing [0] with parsed XML title
        let alts = dedupeAlternateLinks(extractAlternateFeeds(from: text, baseURL: finalURL))
        if !alts.isEmpty {
            var resolved: [Candidate] = []
            if let first = alts.first, let parsed = await fetchAndParseFeed(first.url) {
                resolved.append(parsed)
                for extra in alts.dropFirst().prefix(4) {
                    resolved.append(Candidate(
                        feedURL: extra.url,
                        title: extra.title.isEmpty ? (extra.url.host() ?? extra.url.absoluteString) : extra.title,
                        subtitle: extra.url.host() ?? "",
                        kind: guessKind(extra.url, hint: extra.title),
                        itemCount: 0,
                        artworkURL: nil
                    ))
                }
                return resolved
            }
            for alt in alts.dropFirst().prefix(3) {
                if let parsed = await fetchAndParseFeed(alt.url) {
                    return [parsed]
                }
            }
        }

        // 8. Common fallback paths
        for suffix in ["/feed", "/rss", "/feed.xml", "/rss.xml", "/atom.xml"] {
            if let probe = URL(string: suffix, relativeTo: finalURL)?.absoluteURL,
               let parsed = await fetchAndParseFeed(probe) {
                return [parsed]
            }
        }
        return []
    }

    /// Streams & downsamples artwork to a small thumbnail (≤160 px) so hostile or huge PNGs can never OOM the extension.
    static func fetchArtworkImage(_ url: URL) async -> UIImage? {
        guard let secure = upgradeHTTPS(url),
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

    // MARK: - Resolvers

    private static func resolveApplePodcast(_ url: URL) async -> Candidate? {
        guard let id = firstMatch(url.path, #"/id(\d+)"#) else { return nil }
        var comps = URLComponents(string: "https://itunes.apple.com/lookup")
        comps?.queryItems = [URLQueryItem(name: "id", value: id), URLQueryItem(name: "entity", value: "podcast")]
        guard let apiURL = comps?.url,
              let (text, _) = await fetchText(apiURL),
              let data = text.data(using: .utf8),
              let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let results = obj["results"] as? [[String: Any]],
              let row = results.first(where: { ($0["feedUrl"] as? String)?.isEmpty == false }),
              let feedStr = row["feedUrl"] as? String,
              let feedURL = URL(string: feedStr).flatMap(upgradeHTTPS) else { return nil }
        let title = (row["collectionName"] as? String) ?? (row["trackName"] as? String) ?? (feedURL.host() ?? "Podcast")
        let artist = (row["artistName"] as? String) ?? (feedURL.host() ?? "")
        let count = (row["trackCount"] as? Int) ?? 0
        let artStr = (row["artworkUrl100"] as? String) ?? (row["artworkUrl600"] as? String)
        let artURL = artStr.flatMap(URL.init(string:)).flatMap(upgradeHTTPS)
        return Candidate(feedURL: feedURL, title: title, subtitle: artist, kind: .podcast, itemCount: count, artworkURL: artURL)
    }

    private static func resolveYouTube(_ url: URL, host: String) async -> Candidate? {
        let comps = URLComponents(url: url, resolvingAgainstBaseURL: false)
        if url.path.hasPrefix("/feeds/") {
            return await fetchAndParseFeed(url)
        }
        if let cid = firstMatch(url.path, #"^/channel/(UC[\w-]{22})"#),
           let feedURL = youtubeFeedURL(name: "channel_id", value: cid) {
            return await fetchAndParseFeed(feedURL) ?? Candidate(feedURL: feedURL, title: "YouTube Channel", subtitle: "youtube.com", kind: .youtube, itemCount: 0, artworkURL: nil)
        }
        let list = comps?.queryItems?.first(where: { $0.name == "list" })?.value ?? ""
        let vid = extractYouTubeVideoID(url, host: host)
        // Explicit /playlist URLs or real public playlists (skip auto-generated Mix RD… / Watch Later WL / Liked LL)
        if !list.isEmpty, url.path == "/playlist" || isPublicYouTubePlaylist(list),
           let feedURL = youtubeFeedURL(name: "playlist_id", value: list) {
            if let parsed = await fetchAndParseFeed(feedURL) { return parsed }
            if url.path == "/playlist" {
                return Candidate(feedURL: feedURL, title: "YouTube Playlist", subtitle: "youtube.com", kind: .youtube, itemCount: 0, artworkURL: nil)
            }
            // If a watch?v=...&list=... playlist returned 404, fall through to resolve the video's channel.
        }
        // Video / Shorts / Live / youtu.be -> official public oEmbed -> validated YouTube author_url -> <link rel="alternate">
        if let vid {
            var watchComps = URLComponents(string: "https://www.youtube.com/watch")
            watchComps?.queryItems = [URLQueryItem(name: "v", value: vid)]
            var oembedComps = URLComponents(string: "https://www.youtube.com/oembed")
            oembedComps?.queryItems = [
                URLQueryItem(name: "url", value: watchComps?.url?.absoluteString ?? "https://www.youtube.com/watch?v=\(vid)"),
                URLQueryItem(name: "format", value: "json"),
            ]
            if let oembedURL = oembedComps?.url,
               let (text, _) = await fetchText(oembedURL),
               let data = text.data(using: .utf8),
               let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
               let authorStr = obj["author_url"] as? String,
               let authorURL = URL(string: authorStr).flatMap(upgradeHTTPS),
               cleanHost(authorURL) == "youtube.com" {
                return await resolveYouTubeChannelPage(authorURL, fallbackName: obj["author_name"] as? String)
            }
            return nil
        }
        // Channel @handle / /c/ / /user/ -> <link rel="alternate">
        return await resolveYouTubeChannelPage(url, fallbackName: nil)
    }

    private static func resolveYouTubeChannelPage(_ channelURL: URL, fallbackName: String?) async -> Candidate? {
        guard cleanHost(channelURL) == "youtube.com" else { return nil }
        if let cid = firstMatch(channelURL.path, #"^/channel/(UC[\w-]{22})"#),
           let feedURL = youtubeFeedURL(name: "channel_id", value: cid) {
            return await fetchAndParseFeed(feedURL)
                ?? Candidate(feedURL: feedURL, title: fallbackName ?? "YouTube Channel", subtitle: "youtube.com", kind: .youtube, itemCount: 0, artworkURL: nil)
        }
        guard let (html, finalURL) = await fetchText(channelURL) else { return nil }
        let alts = extractAlternateFeeds(from: html, baseURL: finalURL)
        guard let feedURL = alts.first(where: { isValidYouTubeFeedURL($0.url) })?.url else { return nil }
        return await fetchAndParseFeed(feedURL)
            ?? Candidate(feedURL: feedURL, title: fallbackName ?? "YouTube Channel", subtitle: "youtube.com", kind: .youtube, itemCount: 0, artworkURL: nil)
    }

    private static func youtubeFeedURL(name: String, value: String) -> URL? {
        var comps = URLComponents(string: "https://www.youtube.com/feeds/videos.xml")
        comps?.queryItems = [URLQueryItem(name: name, value: value)]
        return comps?.url
    }

    private static func isValidYouTubeFeedURL(_ url: URL) -> Bool {
        guard url.scheme?.lowercased() == "https",
              url.host()?.lowercased() == "www.youtube.com",
              url.path == "/feeds/videos.xml",
              let items = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems else { return false }
        return items.contains { ($0.name == "channel_id" || $0.name == "playlist_id") && !($0.value ?? "").isEmpty }
    }

    private static func isPublicYouTubePlaylist(_ list: String) -> Bool {
        let up = list.uppercased()
        if up == "WL" || up == "LL" || up.hasPrefix("RD") || up.hasPrefix("LM") { return false }
        return list.range(of: #"^[\w-]{10,}$"#, options: .regularExpression) != nil
    }

    private static func extractYouTubeVideoID(_ url: URL, host: String) -> String? {
        if host == "youtu.be" {
            return firstMatch(url.path, #"^/([\w-]{11})(?:/|$)"#)
        }
        if let v = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems?.first(where: { $0.name == "v" })?.value,
           v.range(of: #"^[\w-]{11}$"#, options: .regularExpression) != nil {
            return v
        }
        return firstMatch(url.path, #"^/(?:shorts|live|embed)/([\w-]{11})(?:/|$)"#)
    }

    // MARK: - Streaming HTTP & Feed Parsing

    private static func fetchAndParseFeed(_ url: URL) async -> Candidate? {
        guard let (text, finalURL) = await fetchText(url) else { return nil }
        return parseFeedSummary(text, feedURL: finalURL)
    }

    private static func fetchText(_ rawURL: URL) async -> (String, URL)? {
        guard let url = upgradeHTTPS(rawURL),
              let (data, http) = await fetchBounded(url, maxBytes: maxTextBytes, allowBinary: false) else { return nil }
        let text = decodeText(data, http)
        let finalURL = http.url.flatMap(upgradeHTTPS) ?? url
        return (text, finalURL)
    }

    /// Streams response bytes up to `maxBytes`, aborting early if `expectedContentLength` exceeds the cap or
    /// the MIME type is obviously non-text media (e.g. shared MP3/MP4/PDF links), preventing Share Extension OOM.
    private static func fetchBounded(_ url: URL, maxBytes: Int, allowBinary: Bool) async -> (Data, HTTPURLResponse)? {
        var req = URLRequest(url: url)
        req.httpShouldHandleCookies = false
        guard let (bytes, resp) = try? await session.bytes(for: req, delegate: RedirectUpgrader.shared),
              let http = resp as? HTTPURLResponse,
              (200..<300).contains(http.statusCode) else { return nil }
        if http.expectedContentLength > Int64(maxBytes) { return nil }
        if !allowBinary, let mime = http.mimeType?.lowercased() {
            let blocked = mime.hasPrefix("audio/") || mime.hasPrefix("video/") || mime.hasPrefix("image/")
                || mime == "application/pdf" || mime == "application/octet-stream" || mime == "application/zip"
            if blocked { return nil }
        }
        var data = Data()
        if http.expectedContentLength > 0 && http.expectedContentLength <= Int64(maxBytes) {
            data.reserveCapacity(Int(http.expectedContentLength))
        }
        do {
            for try await byte in bytes {
                if data.count >= maxBytes { return nil }
                data.append(byte)
            }
        } catch {
            return nil
        }
        return (data, http)
    }

    private static func decodeText(_ data: Data, _ r: HTTPURLResponse) -> String {
        if let s = String(data: data, encoding: .utf8) { return s }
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
            let art = iconStr.flatMap(URL.init(string:)).flatMap(upgradeHTTPS)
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
        let artURL = artRaw.map(decodeEntities).flatMap(URL.init(string:)).flatMap(upgradeHTTPS)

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
                  let secure = upgradeHTTPS(resolved) else { continue }
            // Never let a public web page point feed discovery at local/LAN hosts
            if !isLocalNetwork(baseURL) && isLocalNetwork(secure) { continue }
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

    private static func isPrivateIPv4(_ b0: UInt8, _ b1: UInt8) -> Bool {
        b0 == 127 || b0 == 10 || b0 == 0
            || (b0 == 192 && b1 == 168)
            || (b0 == 172 && (16...31).contains(b1))
            || (b0 == 169 && b1 == 254)
    }

    /// Matches HTTPS.swift's IPv6-safe local-network detection (public IPv6 literals are NOT local).
    private static func isLocalNetwork(_ url: URL) -> Bool {
        guard let h = url.host?.lowercased().trimmingCharacters(in: CharacterSet(charactersIn: "[]")), !h.isEmpty else { return false }
        if h.contains(":") {
            let clean = h.split(separator: "%", maxSplits: 1).first.map(String.init) ?? h
            var addr = in6_addr()
            guard inet_pton(AF_INET6, clean, &addr) == 1 else { return false }
            let b = withUnsafeBytes(of: &addr) { Array($0) }
            let allZero10 = b[0..<10].allSatisfy { $0 == 0 }
            let allZero15 = b[0..<15].allSatisfy { $0 == 0 }
            if allZero15 && (b[15] == 0 || b[15] == 1) { return true }
            if (b[0] & 0xfe) == 0xfc { return true }
            if b[0] == 0xfe && (b[1] & 0xc0) == 0x80 { return true }
            if allZero10 && b[10] == 0xff && b[11] == 0xff { return isPrivateIPv4(b[12], b[13]) }
            return false
        }
        if !h.contains(".") || h.hasSuffix(".local") { return true }
        let labels = h.split(separator: ".", omittingEmptySubsequences: false)
        guard labels.count == 4 else { return false }
        let parts = labels.compactMap { UInt8($0) }
        guard parts.count == 4 else { return false }
        return isPrivateIPv4(parts[0], parts[1])
    }

    private static func upgradeHTTPS(_ url: URL) -> URL? {
        guard let scheme = url.scheme?.lowercased(), (scheme == "https" || scheme == "http"),
              let h = url.host(), !h.isEmpty else { return nil }
        if scheme == "https" || isLocalNetwork(url) { return url }
        var c = URLComponents(url: url, resolvingAgainstBaseURL: false)
        c?.scheme = "https"
        if c?.port == 80 { c?.port = nil }
        return c?.url ?? url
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

    private static func matchGroups(_ s: String, _ pattern: String) -> [String]? {
        guard let re = try? NSRegularExpression(pattern: pattern, options: [.caseInsensitive]),
              let m = re.firstMatch(in: s, range: NSRange(s.startIndex..., in: s)) else { return nil }
        return (1..<m.numberOfRanges).compactMap { Range(m.range(at: $0), in: s).map { String(s[$0]) } }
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

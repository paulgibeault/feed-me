import Foundation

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

    private static let maxBytes = 2 * 1024 * 1024

    /// Discovers one or more feeds from a shared URL. Returns empty if offline or no feed found.
    static func discover(_ rawURL: URL) async -> [Candidate] {
        guard let url = upgradeHTTPS(rawURL) else { return [] }
        let host = (url.host() ?? "").lowercased().replacingOccurrences(of: #"^(www|m|music|old)\."#, with: "", options: .regularExpression)
        let path = url.path

        // 1. Apple Podcasts
        if host == "podcasts.apple.com" || host == "itunes.apple.com" {
            if let c = await resolveApplePodcast(url) { return [c] }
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

        // 7. HTML autodiscovery (<link rel="alternate">)
        let alts = extractAlternateFeeds(from: text, baseURL: finalURL)
        if !alts.isEmpty {
            var resolved: [Candidate] = []
            // Fetch the primary feed for rich metadata; keep additional distinct feeds ready to pick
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
                return dedupeDistinct(resolved)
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

    static func fetchArtwork(_ url: URL) async -> Data? {
        guard let secure = upgradeHTTPS(url) else { return nil }
        var req = URLRequest(url: secure, timeoutInterval: 6)
        req.httpShouldHandleCookies = false
        guard let (data, resp) = try? await session.data(for: req),
              let http = resp as? HTTPURLResponse, (200..<300).contains(http.statusCode),
              data.count <= maxBytes else { return nil }
        return data
    }

    static func normalizedURLString(_ raw: String) -> String {
        guard var s = raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() as String?, !s.isEmpty else { return "" }
        s = s.replacingOccurrences(of: #"^https?://(www\.)?"#, with: "", options: .regularExpression)
        while s.hasSuffix("/") { s.removeLast() }
        return s
    }

    // MARK: - Resolvers

    private static func resolveApplePodcast(_ url: URL) async -> Candidate? {
        guard let id = firstMatch(url.path, #"/id(\d+)"#),
              let apiURL = URL(string: "https://itunes.apple.com/lookup?id=\(id)&entity=podcast"),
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
        if let list = comps?.queryItems?.first(where: { $0.name == "list" })?.value, !list.isEmpty,
           let encoded = list.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed),
           let feedURL = URL(string: "https://www.youtube.com/feeds/videos.xml?playlist_id=\(encoded)") {
            return await fetchAndParseFeed(feedURL) ?? Candidate(feedURL: feedURL, title: "YouTube Playlist", subtitle: "youtube.com", kind: .youtube, itemCount: 0, artworkURL: nil)
        }
        if let cid = firstMatch(url.path, #"^/channel/(UC[\w-]{22})"#),
           let feedURL = URL(string: "https://www.youtube.com/feeds/videos.xml?channel_id=\(cid)") {
            return await fetchAndParseFeed(feedURL) ?? Candidate(feedURL: feedURL, title: "YouTube Channel", subtitle: "youtube.com", kind: .youtube, itemCount: 0, artworkURL: nil)
        }
        // Video / Shorts / Live / youtu.be -> official public oEmbed -> channel author_url -> <link rel="alternate">
        if let vid = extractYouTubeVideoID(url, host: host) {
            let watch = "https://www.youtube.com/watch?v=\(vid)"
            if let enc = watch.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed),
               let oembedURL = URL(string: "https://www.youtube.com/oembed?url=\(enc)&format=json"),
               let (text, _) = await fetchText(oembedURL),
               let data = text.data(using: .utf8),
               let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
               let authorStr = obj["author_url"] as? String,
               let authorURL = URL(string: authorStr).flatMap(upgradeHTTPS) {
                return await resolveYouTubeChannelPage(authorURL, fallbackName: obj["author_name"] as? String)
            }
            return nil
        }
        // Channel @handle / /c/ / /user/ -> <link rel="alternate">
        return await resolveYouTubeChannelPage(url, fallbackName: nil)
    }

    private static func resolveYouTubeChannelPage(_ channelURL: URL, fallbackName: String?) async -> Candidate? {
        if let cid = firstMatch(channelURL.path, #"^/channel/(UC[\w-]{22})"#),
           let feedURL = URL(string: "https://www.youtube.com/feeds/videos.xml?channel_id=\(cid)") {
            return await fetchAndParseFeed(feedURL)
                ?? Candidate(feedURL: feedURL, title: fallbackName ?? "YouTube Channel", subtitle: "youtube.com", kind: .youtube, itemCount: 0, artworkURL: nil)
        }
        guard let (html, finalURL) = await fetchText(channelURL) else { return nil }
        let alts = extractAlternateFeeds(from: html, baseURL: finalURL)
        guard let feedURL = alts.first(where: { $0.url.absoluteString.contains("youtube.com/feeds/videos.xml") })?.url else { return nil }
        return await fetchAndParseFeed(feedURL)
            ?? Candidate(feedURL: feedURL, title: fallbackName ?? "YouTube Channel", subtitle: "youtube.com", kind: .youtube, itemCount: 0, artworkURL: nil)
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

    // MARK: - HTTP & Feed Parsing

    private static func fetchAndParseFeed(_ url: URL) async -> Candidate? {
        guard let (text, finalURL) = await fetchText(url) else { return nil }
        return parseFeedSummary(text, feedURL: finalURL)
    }

    private static func fetchText(_ rawURL: URL) async -> (String, URL)? {
        guard let url = upgradeHTTPS(rawURL) else { return nil }
        var req = URLRequest(url: url)
        req.httpShouldHandleCookies = false
        guard let (data, resp) = try? await session.data(for: req),
              let http = resp as? HTTPURLResponse,
              (200..<300).contains(http.statusCode),
              data.count <= maxBytes else { return nil }
        let text = String(data: data, encoding: .utf8) ?? String(decoding: data, as: UTF8.self)
        let finalURL = http.url.flatMap(upgradeHTTPS) ?? url
        return (text, finalURL)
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

        // RSS / Atom XML (lightweight regex summary: avoids loading giant DOMs in memory-limited extensions)
        guard trimmed.range(of: #"<(?:rss|feed|rdf:RDF)\b"#, options: [.regularExpression, .caseInsensitive]) != nil else {
            return nil
        }
        // Extract header before first <item> or <entry> so we read feed title/description, not item #1's
        let headEnd = trimmed.range(of: #"<(?:item|entry)[\s>]"#, options: [.regularExpression, .caseInsensitive])?.lowerBound ?? trimmed.endIndex
        let header = String(trimmed[..<headEnd])

        let title = decodeEntities(firstMatch(header, #"<title(?:\s[^>]*)?>([\s\S]*?)</title>"#) ?? "")
        let desc = decodeEntities(
            firstMatch(header, #"<(?:subtitle|description|itunes:summary)(?:\s[^>]*)?>([\s\S]*?)</(?:subtitle|description|itunes:summary)>"#)
                ?? firstMatch(header, #"<itunes:author[^>]*>([\s\S]*?)</itunes:author>"#)
                ?? ""
        )
        let artRaw = firstMatch(header, #"<itunes:image[^>]*\bhref=["']([^"']+)["']"#)
            ?? firstMatch(header, #"<image[^>]*>[\s\S]*?<url[^>]*>([\s\S]*?)</url>"#)
            ?? firstMatch(header, #"<logo[^>]*>([\s\S]*?)</logo>"#)
        let artURL = artRaw.map(decodeEntities).flatMap(URL.init(string:)).flatMap(upgradeHTTPS)

        let itemCount = countMatches(trimmed, #"<(?:item|entry)(?:\s|>)"#)
        let isYouTube = feedURL.host()?.lowercased().contains("youtube.com") == true
        let hasAudio = trimmed.range(of: #"<enclosure[^>]*\btype=["']audio/"#, options: [.regularExpression, .caseInsensitive]) != nil
            || header.range(of: #"itunes:"#, options: .caseInsensitive) != nil && trimmed.range(of: #"<enclosure\b"#, options: .caseInsensitive) != nil
        let kind: Kind = isYouTube ? .youtube : hasAudio ? .podcast : .articles

        let cleanTitle = title.isEmpty ? (feedURL.host() ?? feedURL.absoluteString) : title
        let cleanSub = stripHTML(desc).isEmpty ? (feedURL.host() ?? "") : stripHTML(desc)
        return Candidate(feedURL: feedURL, title: cleanTitle, subtitle: cleanSub, kind: kind, itemCount: itemCount, artworkURL: artURL)
    }

    private struct AltLink { let url: URL; let title: String }

    private static func extractAlternateFeeds(from html: String, baseURL: URL) -> [AltLink] {
        guard let re = try? NSRegularExpression(pattern: #"<link\b[^>]*>"#, options: [.caseInsensitive]) else { return [] }
        let ns = html as NSString
        let matches = re.matches(in: html, range: NSRange(location: 0, length: ns.length))
        var out: [AltLink] = []
        var seen = Set<String>()
        for m in matches {
            let tag = ns.substring(with: m.range)
            guard let rel = attr("rel", in: tag), rel.lowercased().split(whereSeparator: \.isWhitespace).contains("alternate") else { continue }
            guard let type = attr("type", in: tag),
                  type.range(of: #"rss|atom|feed\+json|xml"#, options: [.regularExpression, .caseInsensitive]) != nil else { continue }
            guard let href = attr("href", in: tag),
                  let resolved = URL(string: decodeEntities(href), relativeTo: baseURL)?.absoluteURL,
                  let secure = upgradeHTTPS(resolved) else { continue }
            let key = normalizedURLString(secure.absoluteString)
            guard !key.isEmpty, seen.insert(key).inserted else { continue }
            let title = decodeEntities(attr("title", in: tag) ?? "")
            out.append(AltLink(url: secure, title: title))
        }
        let primary = out.filter { !$0.url.path.lowercased().contains("comments/feed") && $0.title.range(of: #"\bcomments?\b"#, options: [.regularExpression, .caseInsensitive]) == nil }
        return primary.isEmpty ? out : primary
    }

    private static func dedupeDistinct(_ list: [Candidate]) -> [Candidate] {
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

    private static func upgradeHTTPS(_ url: URL) -> URL? {
        guard let scheme = url.scheme?.lowercased(), (scheme == "https" || scheme == "http"),
              let h = url.host(), !h.isEmpty else { return nil }
        if scheme == "https" { return url }
        // Only upgrade non-local addresses (matches HTTPS.swift)
        let lower = h.lowercased()
        if !lower.contains(".") || lower.hasSuffix(".local") || lower == "127.0.0.1" { return url }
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

    private static func firstMatch(_ s: String, _ pattern: String) -> String? {
        guard let re = try? NSRegularExpression(pattern: pattern, options: [.caseInsensitive]),
              let m = re.firstMatch(in: s, range: NSRange(s.startIndex..., in: s)),
              m.numberOfRanges > 1,
              let r = Range(m.range(at: 1), in: s) else { return nil }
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
        return s.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private static func stripHTML(_ s: String) -> String {
        s.replacingOccurrences(of: #"<[^>]+>"#, with: " ", options: .regularExpression)
            .replacingOccurrences(of: #"\s+"#, with: " ", options: .regularExpression)
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }
}

import ImageIO
import UIKit

/// The shows' pictures for the Listening widget's grid. A widget can't load pictures while it draws, so when the
/// page's snapshot names shows, the app fetches each picture once, crops it square, shrinks it and keeps it in the
/// App Group (`SharedStore.showArtFile`: named by the feed and the picture's address, so a show's new picture is a new
/// file). Pictures of shows no longer listed are removed. The widget is reloaded only when a picture was added or
/// removed: the snapshot itself reloads it for counts and order.
///
/// Like the episode artwork (AudioEngine): https only (http upgraded), no cookies, a size limit; the app's own copies of
/// site icons (`feedme-img://`) are read from ImageStore without the network.
@MainActor
enum ShowArt {
    /// Pixels on a side: a medium widget's tile is about 60 points (180 pixels at 3×), the small one's about 58.
    nonisolated static let side = 180
    nonisolated static let maxBytes = 5_000_000
    private static var running: Task<Void, Never>?
    private static var wanted: [ShowInfo] = []
    /// Addresses that failed this session (not a picture, too large, no https): not asked again until the app restarts.
    private static var failed = Set<String>()

    /// After each snapshot. Coalesces: a sync already running picks up the newest list when it's done.
    static func sync(_ shows: [ShowInfo]) {
        guard let dir = SharedStore.showArtDir else { return } // no App Group, no widgets
        wanted = shows
        guard running == nil else { return }
        running = Task {
            var changed = false
            var done: [ShowInfo]? = nil
            while done != wanted {
                let list = wanted
                done = list
                changed = await fetchMissing(list, dir: dir) || changed
                changed = prune(list, dir: dir) || changed
            }
            running = nil
            if changed { Shortcuts.reloadWidgets(WidgetKind.listening) }
        }
    }

    /// Fetches the pictures not kept yet, a few at a time. Returns whether any was added.
    private static func fetchMissing(_ shows: [ShowInfo], dir: URL) async -> Bool {
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let todo = shows.compactMap { s -> (String, URL)? in
            guard let art = s.art, !failed.contains(art), let file = SharedStore.showArtFile(s),
                  !FileManager.default.fileExists(atPath: file.path) else { return nil }
            return (art, file)
        }
        guard !todo.isEmpty else { return false }
        var added = false
        for chunk in stride(from: 0, to: todo.count, by: 3).map({ Array(todo[$0..<min($0 + 3, todo.count)]) }) {
            let results = await withTaskGroup(of: (String, URL, Data?).self) { group in
                for (art, file) in chunk { group.addTask { (art, file, await picture(art)) } }
                var out: [(String, URL, Data?)] = []
                for await r in group { out.append(r) }
                return out
            }
            for (art, file, data) in results {
                guard let data else { failed.insert(art); continue }
                if (try? data.write(to: file, options: .atomic)) != nil { added = true }
            }
        }
        return added
    }

    /// Removes the pictures of shows no longer listed (and a show's old picture). Returns whether any was removed.
    private static func prune(_ shows: [ShowInfo], dir: URL) -> Bool {
        let keep = Set(shows.compactMap { SharedStore.showArtFile($0)?.lastPathComponent })
        let files = (try? FileManager.default.contentsOfDirectory(atPath: dir.path)) ?? []
        var removed = false
        for f in files where !keep.contains(f) {
            if (try? FileManager.default.removeItem(at: dir.appendingPathComponent(f))) != nil { removed = true }
        }
        return removed
    }

    /// The picture at `art`, square and small, as JPEG; nil when it can't be had.
    nonisolated static func picture(_ art: String) async -> Data? {
        let data: Data
        if let local = await ImageStore.shared.localFile(art) {
            guard let d = try? Data(contentsOf: local) else { return nil }
            data = d
        } else {
            guard let raw = URL(string: art), raw.isWebURL else { return nil }
            var req = URLRequest(url: raw.upgradedToHTTPS, timeoutInterval: 15)
            req.httpShouldHandleCookies = false
            guard let (d, _) = try? await NativeFetch.mediaSession.limitedData(for: req, max: maxBytes, delegate: UpgradeRedirects.shared, check: { r in
                guard let http = r as? HTTPURLResponse, (200..<300).contains(http.statusCode),
                      http.mimeType?.hasPrefix("text/") != true else { throw NativeFetch.FetchError("Not a picture") }
            }) else { return nil }
            data = d
        }
        return await Task.detached(priority: .utility) { square(data) }.value
    }

    /// Decodes straight to a small size (a full decode of a large picture takes a lot of memory), crops the middle
    /// square (YouTube's pictures are 16:9) and draws it on white (transparent icons).
    nonisolated static func square(_ data: Data) -> Data? {
        guard let src = CGImageSourceCreateWithData(data as CFData, nil), CGImageSourceGetCount(src) > 0,
              let props = CGImageSourceCopyPropertiesAtIndex(src, 0, nil) as? [CFString: Any],
              let pw = props[kCGImagePropertyPixelWidth] as? Double, let ph = props[kCGImagePropertyPixelHeight] as? Double,
              min(pw, ph) >= 16 else { return nil }
        // the short side at `side` pixels; the long one at most 8 times that (a 16×40000 strip isn't decoded 4.5 million
        // pixels long: it's drawn a little blurry instead)
        let longest = min(Double(side) * 8, Double(side) * max(pw, ph) / min(pw, ph))
        guard let cg = CGImageSourceCreateThumbnailAtIndex(src, 0, [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: Int(longest.rounded()),
        ] as CFDictionary) else { return nil }
        let img = UIImage(cgImage: cg)
        let s = CGFloat(side), scale = s / min(img.size.width, img.size.height)
        let w = img.size.width * scale, h = img.size.height * scale
        let fmt = UIGraphicsImageRendererFormat(); fmt.scale = 1; fmt.opaque = true
        let out = UIGraphicsImageRenderer(size: CGSize(width: s, height: s), format: fmt).image { ctx in
            UIColor.white.setFill(); ctx.fill(CGRect(x: 0, y: 0, width: s, height: s))
            img.draw(in: CGRect(x: (s - w) / 2, y: (s - h) / 2, width: w, height: h))
        }
        return out.jpegData(compressionQuality: 0.8)
    }
}

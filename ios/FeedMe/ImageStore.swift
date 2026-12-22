import CryptoKit
import ImageIO
import UIKit
import WebKit

/// Pictures from articles saved for offline reading. The app fetches each one, shrinks it to a JPEG at most 1000
/// pixels wide and keeps it in Application Support/Pictures (not Caches: iOS may empty that); the article only holds a short `feedme-img://p/<hash>.jpg` address,
/// which this scheme handler serves. Nothing large goes through the bridge or into the page's article store.
final class ImageStore: NSObject, WKURLSchemeHandler, @unchecked Sendable {
    static let shared = ImageStore()
    static let scheme = "feedme-img"

    private let dir: URL = {
        let d = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0].appendingPathComponent("Pictures", isDirectory: true)
        try? FileManager.default.createDirectory(at: d, withIntermediateDirectories: true)
        var v = URLResourceValues(); v.isExcludedFromBackup = true
        var dd = d; try? dd.setResourceValues(v)
        return d
    }()

    private func name(_ url: String) -> String {
        SHA256.hash(data: Data(url.utf8)).prefix(16).map { String(format: "%02x", $0) }.joined() + ".jpg"
    }

    /// Fetch, shrink and keep a picture → its feedme-img address.
    func save(_ original: URL) async throws -> String {
        let url = original.upgradedToHTTPS // the http and https copies of a picture are one file
        let n = name(url.absoluteString), file = dir.appendingPathComponent(n)
        if FileManager.default.fileExists(atPath: file.path) {
            // another article uses it too: keep it as long as the newest of them
            try? FileManager.default.setAttributes([.modificationDate: Date()], ofItemAtPath: file.path)
            return "\(Self.scheme)://p/\(n)"
        }
        var req = URLRequest(url: url, timeoutInterval: 20)
        req.httpShouldHandleCookies = false
        let data: Data, response: URLResponse
        do { (data, response) = try await NativeFetch.mediaSession.data(for: req, delegate: UpgradeRedirects.shared) }
        catch { throw HTTPSOnly.explain(error, upgraded: url != original) }
        guard (200..<300).contains((response as? HTTPURLResponse)?.statusCode ?? 0), response.mimeType?.hasPrefix("image/") == true else { throw NativeFetch.FetchError("Not a picture") }
        guard data.count < 15_000_000 else { throw NativeFetch.FetchError("Picture too large") }
        let jpeg = try await Task.detached(priority: .utility) { () throws -> Data in
            // decode straight to at most 1000 px: a full decode of a huge photo can take hundreds of MB
            guard let src = CGImageSourceCreateWithData(data as CFData, nil),
                  let props = CGImageSourceCopyPropertiesAtIndex(src, 0, nil) as? [CFString: Any],
                  let pw = props[kCGImagePropertyPixelWidth] as? Double, let ph = props[kCGImagePropertyPixelHeight] as? Double,
                  pw >= 120, pw > 0, ph > 0,
                  let thumb = CGImageSourceCreateThumbnailAtIndex(src, 0, [
                      kCGImageSourceCreateThumbnailFromImageAlways: true,
                      kCGImageSourceCreateThumbnailWithTransform: true,
                      kCGImageSourceThumbnailMaxPixelSize: Int(max(1000, 1000 * ph / pw).rounded()),
                  ] as CFDictionary)
            else { throw NativeFetch.FetchError("Too small or unreadable") }
            let img = UIImage(cgImage: thumb)
            let w = min(1000, img.size.width), size = CGSize(width: w, height: (img.size.height * w / img.size.width).rounded())
            let fmt = UIGraphicsImageRendererFormat(); fmt.scale = 1; fmt.opaque = true
            let out = UIGraphicsImageRenderer(size: size, format: fmt).image { ctx in
                UIColor.white.setFill(); ctx.fill(CGRect(origin: .zero, size: size))
                img.draw(in: CGRect(origin: .zero, size: size))
            }
            guard let d = out.jpegData(compressionQuality: 0.72) else { throw NativeFetch.FetchError("Couldn't convert") }
            return d
        }.value
        try jpeg.write(to: file, options: .atomic)
        return "\(Self.scheme)://p/\(n)"
    }

    /// A site's icon (apple-touch-icon, favicon.ico, …) → its feedme-img address: a PNG at most 128 px, transparency
    /// kept. Small icons are fine here (16 px favicons); servers often call .ico files application/octet-stream, so
    /// anything ImageIO can read counts. The page remembers the address and asks again with `fresh` once a month (the
    /// site may have a new icon); `prune` removes icons not fetched for 90 days.
    func saveIcon(_ original: URL, fresh: Bool = false) async throws -> String {
        let url = original.upgradedToHTTPS
        let n = String(name(url.absoluteString).dropLast(4)) + ".png", file = dir.appendingPathComponent(n)
        if !fresh && FileManager.default.fileExists(atPath: file.path) { return "\(Self.scheme)://p/\(n)" }
        var req = URLRequest(url: url, timeoutInterval: 15)
        req.httpShouldHandleCookies = false
        let data: Data, response: URLResponse
        do { (data, response) = try await NativeFetch.mediaSession.data(for: req, delegate: UpgradeRedirects.shared) }
        catch { throw HTTPSOnly.explain(error, upgraded: url != original) }
        guard (200..<300).contains((response as? HTTPURLResponse)?.statusCode ?? 0), response.mimeType?.hasPrefix("text/") != true else { throw NativeFetch.FetchError("Not a picture") }
        guard data.count < 2_000_000 else { throw NativeFetch.FetchError("Icon too large") }
        let png = try await Task.detached(priority: .utility) { () throws -> Data in
            // an .ico holds several sizes: take the largest
            guard let src = CGImageSourceCreateWithData(data as CFData, nil), CGImageSourceGetCount(src) > 0 else { throw NativeFetch.FetchError("Unreadable icon") }
            var best = 0, bestW = 0.0
            for i in 0..<CGImageSourceGetCount(src) {
                let p = CGImageSourceCopyPropertiesAtIndex(src, i, nil) as? [CFString: Any]
                let w = p?[kCGImagePropertyPixelWidth] as? Double ?? 0
                if w > bestW { best = i; bestW = w }
            }
            guard bestW >= 16, let img = CGImageSourceCreateThumbnailAtIndex(src, best, [
                kCGImageSourceCreateThumbnailFromImageAlways: true,
                kCGImageSourceCreateThumbnailWithTransform: true,
                kCGImageSourceThumbnailMaxPixelSize: 128,
            ] as CFDictionary), let d = UIImage(cgImage: img).pngData() else { throw NativeFetch.FetchError("Unreadable icon") }
            return d
        }.value
        try png.write(to: file, options: .atomic)
        return "\(Self.scheme)://p/\(n)"
    }

    /// The file behind one of this store's `feedme-img://p/<hash>.jpg|png` addresses, nil for any other address.
    func localFile(_ address: String) -> URL? {
        guard let u = URL(string: address), u.scheme == Self.scheme, u.host() == "p" else { return nil }
        let n = u.lastPathComponent, stem = n.dropLast(4)
        guard n.count == 36, n.hasSuffix(".jpg") || n.hasSuffix(".png"), stem.allSatisfy(\.isHexDigit) else { return nil }
        return dir.appendingPathComponent(n)
    }

    /// Remove pictures not used for `days` (their articles have aged out), and site icons (.png) not fetched for 90
    /// days: the page fetches the icon of every site it still follows afresh each month, so those are the sites
    /// nobody follows any more (one still followed just gets looked up again if its file is gone).
    func prune(olderThan days: Double) {
        let pictures = Date().addingTimeInterval(-days * 86400), icons = Date().addingTimeInterval(-90 * 86400)
        for f in (try? FileManager.default.contentsOfDirectory(at: dir, includingPropertiesForKeys: [.contentModificationDateKey])) ?? [] {
            let cutoff = f.pathExtension == "png" ? icons : pictures
            if let d = (try? f.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate, d < cutoff {
                try? FileManager.default.removeItem(at: f)
            }
        }
    }

    // MARK: WKURLSchemeHandler

    func webView(_ webView: WKWebView, start task: any WKURLSchemeTask) {
        let n = task.request.url?.lastPathComponent ?? ""
        let stem = n.dropLast(4)
        let validHex = n.count == 36 && (n.hasSuffix(".jpg") || n.hasSuffix(".png")) && stem.allSatisfy(\.isHexDigit)
        let file = dir.appendingPathComponent(n)
        guard validHex, let data = try? Data(contentsOf: file) else {
            task.didFailWithError(URLError(.fileDoesNotExist)); return
        }
        task.didReceive(URLResponse(url: task.request.url!, mimeType: n.hasSuffix(".png") ? "image/png" : "image/jpeg", expectedContentLength: data.count, textEncodingName: nil))
        task.didReceive(data)
        task.didFinish()
    }

    func webView(_ webView: WKWebView, stop task: any WKURLSchemeTask) {}
}

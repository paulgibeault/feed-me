import CryptoKit
import Foundation
import UIKit

/// Episode downloads for listening without a connection. A background session keeps them going after the app
/// leaves the screen (iOS finishes them and wakes the app). Files live in Application Support/Episodes, named by
/// a hash of the episode URL plus the extension of what the server actually sent, so the page only ever deals in
/// episode URLs.
@MainActor
final class Downloads: NSObject {
    static let shared = Downloads()

    /// (state) → the page: url, state ("progress" | "done" | "error" | "removed"), p (0…1), error
    var onEvent: (([String: Any]) -> Void)?
    /// Set by the app delegate when iOS relaunches the app to finish background downloads.
    var backgroundCompletion: (() -> Void)?

    private static let sessionID = "dev.garage.feedme.downloads"
    private static let pendingKey = "feedme.downloads.pendingDelete"
    private static let indexKey = "feedme.downloads.index" // url → [finished at (ms), bytes], for clean-up and space
    private var index: [String: [Double]] {
        get { UserDefaults.standard.dictionary(forKey: Self.indexKey) as? [String: [Double]] ?? [:] }
        set { UserDefaults.standard.set(newValue, forKey: Self.indexKey) }
    }
    private lazy var session: URLSession = {
        let c = URLSessionConfiguration.background(withIdentifier: Self.sessionID)
        c.sessionSendsLaunchEvents = true
        c.isDiscretionary = false
        c.httpAdditionalHeaders = ["User-Agent": "Mozilla/5.0 (compatible; FeedMe/1.0; +RSS reader)"]
        return URLSession(configuration: c, delegate: self, delegateQueue: .main)
    }()
    private var progress: [String: Double] = [:]  // url → 0…1 while downloading
    private var cancelled: Set<String> = []       // a finish that races a cancel is thrown away
    private var lastSent: [String: Date] = [:]
    /// Removed while the player had them open: deleted once it lets go. Kept on disk, so a kill doesn't resurrect them.
    private var pendingDelete: Set<String> {
        get { Set(UserDefaults.standard.stringArray(forKey: Self.pendingKey) ?? []) }
        set { UserDefaults.standard.set(Array(newValue), forKey: Self.pendingKey) }
    }
    private var tasksLoaded: Task<Void, Never>?

    private let dir: URL = {
        let d = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0].appendingPathComponent("Episodes", isDirectory: true)
        try? FileManager.default.createDirectory(at: d, withIntermediateDirectories: true)
        var v = URLResourceValues(); v.isExcludedFromBackup = true
        var dd = d; try? dd.setResourceValues(v)
        return d
    }()

    private override init() {
        super.init()
        // nothing is playing at launch: finish deletions a kill interrupted
        for url in pendingDelete { deleteFiles(url) }
        pendingDelete = []
        // pick up downloads that were running when the app last quit (answers to the page wait for this)
        tasksLoaded = Task {
            let tasks = await session.allTasks
            for t in tasks where t.state == .running || t.state == .suspended {
                if let u = t.taskDescription { progress[u] = t.progress.fractionCompleted }
            }
        }
    }

    // MARK: files

    private func hash(_ url: String) -> String {
        SHA256.hash(data: Data(url.utf8)).prefix(16).map { String(format: "%02x", $0) }.joined()
    }

    private func files(for url: String) -> [URL] {
        let h = hash(url) + "."
        return ((try? FileManager.default.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil)) ?? [])
            .filter { $0.lastPathComponent.hasPrefix(h) }
    }

    private func deleteFiles(_ url: String) {
        for f in files(for: url) { try? FileManager.default.removeItem(at: f) }
        index[url] = nil
    }

    /// The downloaded file for an episode, if there is one.
    func localFile(for url: String) -> URL? {
        pendingDelete.contains(url) ? nil : files(for: url).first
    }

    /// AVFoundation goes by a local file's extension, so it comes from what the server sent, not the episode URL.
    /// nil = not audio (an error or login page answered with 200).
    nonisolated private static func audioExtension(_ r: URLResponse?, url: String) -> String? {
        let known = ["mp3", "m4a", "mp4", "aac", "wav", "ogg", "opus", "m4b", "mov"]
        switch r?.mimeType?.lowercased() ?? "" {
        case "audio/mpeg", "audio/mp3", "audio/mpeg3", "audio/x-mpeg": return "mp3"
        case "audio/mp4", "audio/x-m4a", "audio/m4a", "audio/aac", "audio/x-aac", "audio/aacp": return "m4a"
        case "audio/x-m4b": return "m4b"
        case "video/mp4": return "mp4"
        case "video/quicktime": return "mov"
        case "audio/wav", "audio/x-wav", "audio/wave": return "wav"
        case "audio/ogg", "application/ogg": return "ogg"
        case "audio/opus": return "opus"
        case let m where m.hasPrefix("text/") || m.contains("html") || m.contains("json") || m.contains("xml"): return nil
        default: // application/octet-stream and friends: trust a file name that says what it is
            for name in [r?.suggestedFilename, URL(string: url)?.lastPathComponent] {
                if let e = name.map({ ($0 as NSString).pathExtension.lowercased() }), known.contains(e) { return e }
            }
            return "mp3"
        }
    }

    // MARK: commands from the page

    /// `wifiOnly` waits for Wi-Fi rather than using mobile data.
    func start(_ url: String, wifiOnly: Bool = false) {
        if pendingDelete.contains(url) && AudioEngine.shared.currentKey == url && !files(for: url).isEmpty {
            pendingDelete.remove(url) // removed and re-added while playing: the file is still there
            return send(url, "done", p: 1)
        }
        guard localFile(for: url) == nil, progress[url] == nil, let u = URL(string: url), u.scheme?.hasPrefix("http") == true else { return }
        cancelled.remove(url)
        var req = URLRequest(url: u)
        req.allowsCellularAccess = !wifiOnly
        req.allowsExpensiveNetworkAccess = !wifiOnly
        let task = session.downloadTask(with: req)
        task.taskDescription = url
        progress[url] = 0
        task.resume()
        send(url, "progress", p: 0)
    }

    func remove(_ url: String) {
        if progress[url] != nil {
            cancelled.insert(url)
            progress[url] = nil
            session.getAllTasks { tasks in tasks.filter { $0.taskDescription == url }.forEach { $0.cancel() } }
        } else if AudioEngine.shared.currentKey == url {
            pendingDelete.insert(url) // playing from it
        } else {
            deleteFiles(url)
        }
        send(url, "removed")
    }

    /// The player moved on: delete files that were removed while it was playing them.
    func playerReleased() {
        for url in pendingDelete where AudioEngine.shared.currentKey != url {
            deleteFiles(url)
            pendingDelete.remove(url)
        }
    }

    /// Everything downloaded or downloading, for the page to show.
    func list(_ urls: [String]) async -> [[String: Any]] {
        await tasksLoaded?.value
        return urls.compactMap { url in
            if let p = progress[url] { return ["url": url, "state": "progress", "p": p] }
            if localFile(for: url) != nil { return ["url": url, "state": "done", "p": 1] }
            return nil
        }
    }

    /// Every finished download (for clean-up and the space limit): url, at (ms), bytes.
    func all() -> [[String: Any]] {
        var idx = index, out: [[String: Any]] = []
        for (url, v) in idx {
            guard !pendingDelete.contains(url), let f = files(for: url).first else { idx[url] = nil; continue }
            let bytes = (try? f.resourceValues(forKeys: [.fileSizeKey]).fileSize).flatMap { $0 } ?? Int(v.last ?? 0)
            out.append(["url": url, "at": v.first ?? 0, "bytes": bytes])
        }
        if idx.count != index.count { index = idx }
        return out
    }

    private func send(_ url: String, _ state: String, p: Double? = nil, error: String? = nil) {
        var d: [String: Any] = ["url": url, "state": state]
        if let p { d["p"] = p }
        if let error { d["error"] = error }
        onEvent?(d)
    }
}

extension Downloads: URLSessionDownloadDelegate {
    nonisolated func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask, didFinishDownloadingTo location: URL) {
        // the temporary file is gone once this returns: move it synchronously (delegate queue is main)
        guard let url = downloadTask.taskDescription else { return }
        let status = (downloadTask.response as? HTTPURLResponse)?.statusCode ?? 200
        let ext = Self.audioExtension(downloadTask.response, url: url)
        MainActor.assumeIsolated {
            progress[url] = nil
            if cancelled.remove(url) != nil { return } // cancelled while it finished
            guard status < 400, let ext else {
                return send(url, "error", error: status >= 400 ? "HTTP \(status)" : "Not an audio file")
            }
            // never swap a file out from under the player
            if AudioEngine.shared.currentKey == url, localFile(for: url) != nil { return send(url, "done", p: 1) }
            deleteFiles(url)
            do {
                let dest = dir.appendingPathComponent(hash(url) + "." + ext)
                try FileManager.default.moveItem(at: location, to: dest)
                let bytes = (try? dest.resourceValues(forKeys: [.fileSizeKey]).fileSize).flatMap { $0 } ?? 0
                index[url] = [Date().timeIntervalSince1970 * 1000, Double(bytes)]
                send(url, "done", p: 1)
            } catch {
                send(url, "error", error: error.localizedDescription)
            }
        }
    }

    nonisolated func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask, didWriteData _: Int64, totalBytesWritten: Int64, totalBytesExpectedToWrite: Int64) {
        guard let url = downloadTask.taskDescription, totalBytesExpectedToWrite > 0 else { return }
        let p = Double(totalBytesWritten) / Double(totalBytesExpectedToWrite)
        MainActor.assumeIsolated {
            guard !cancelled.contains(url) else { return }
            progress[url] = p
            // a few updates a second at most: the page may be frozen and these would queue up
            if Date().timeIntervalSince(lastSent[url] ?? .distantPast) > 0.5, UIApplication.shared.applicationState == .active {
                lastSent[url] = Date()
                send(url, "progress", p: p)
            }
        }
    }

    nonisolated func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        guard let error, let url = task.taskDescription else { return }
        let wasCancel = (error as NSError).code == NSURLErrorCancelled
        MainActor.assumeIsolated {
            progress[url] = nil
            if cancelled.remove(url) == nil, !wasCancel { send(url, "error", error: error.localizedDescription) }
        }
    }

    nonisolated func urlSessionDidFinishEvents(forBackgroundURLSession session: URLSession) {
        MainActor.assumeIsolated {
            backgroundCompletion?()
            backgroundCompletion = nil
        }
    }
}

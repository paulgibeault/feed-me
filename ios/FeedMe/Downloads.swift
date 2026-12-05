import CryptoKit
import Foundation
import UIKit

/// Episode downloads for listening without a connection. A background session keeps them going after the app
/// leaves the screen (iOS finishes them and wakes the app). Files live in Application Support/Episodes, named by
/// a hash of the episode URL, so the page only ever deals in episode URLs.
@MainActor
final class Downloads: NSObject {
    static let shared = Downloads()

    /// (state) → the page: url, state ("progress" | "done" | "error" | "removed"), p (0…1), error
    var onEvent: (([String: Any]) -> Void)?
    /// Set by the app delegate when iOS relaunches the app to finish background downloads.
    var backgroundCompletion: (() -> Void)?

    private static let sessionID = "dev.garage.feedme.downloads"
    private lazy var session: URLSession = {
        let c = URLSessionConfiguration.background(withIdentifier: Self.sessionID)
        c.sessionSendsLaunchEvents = true
        c.isDiscretionary = false
        c.httpAdditionalHeaders = ["User-Agent": "Mozilla/5.0 (compatible; FeedMe/1.0; +RSS reader)"]
        return URLSession(configuration: c, delegate: self, delegateQueue: .main)
    }()
    private var progress: [String: Double] = [:]  // url → 0…1 while downloading
    private var lastSent: [String: Date] = [:]
    private var pendingDelete: Set<String> = []    // removed while playing: deleted when the player lets go

    private let dir: URL = {
        let d = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0].appendingPathComponent("Episodes", isDirectory: true)
        try? FileManager.default.createDirectory(at: d, withIntermediateDirectories: true)
        var v = URLResourceValues(); v.isExcludedFromBackup = true
        var dd = d; try? dd.setResourceValues(v)
        return d
    }()

    private override init() {
        super.init()
        // pick up downloads that were running when the app last quit
        session.getAllTasks { tasks in
            Task { @MainActor in
                for t in tasks { if let u = t.taskDescription { self.progress[u] = t.progress.fractionCompleted } }
            }
        }
    }

    // MARK: files

    private func file(for url: String) -> URL {
        let hash = SHA256.hash(data: Data(url.utf8)).prefix(16).map { String(format: "%02x", $0) }.joined()
        let ext = URL(string: url)?.pathExtension.lowercased() ?? ""
        return dir.appendingPathComponent(hash + "." + (["mp3", "m4a", "mp4", "aac", "wav", "ogg", "opus", "m4b"].contains(ext) ? ext : "mp3"))
    }

    /// The downloaded file for an episode, if there is one.
    func localFile(for url: String) -> URL? {
        let f = file(for: url)
        return !pendingDelete.contains(url) && FileManager.default.fileExists(atPath: f.path) ? f : nil
    }

    // MARK: commands from the page

    func start(_ url: String) {
        guard localFile(for: url) == nil, progress[url] == nil, let u = URL(string: url), u.scheme?.hasPrefix("http") == true else { return }
        pendingDelete.remove(url)
        let task = session.downloadTask(with: u)
        task.taskDescription = url
        progress[url] = 0
        task.resume()
        send(url, "progress", p: 0)
    }

    func cancel(_ url: String) {
        session.getAllTasks { tasks in
            Task { @MainActor in
                tasks.filter { $0.taskDescription == url }.forEach { $0.cancel() }
                self.progress[url] = nil
                self.send(url, "removed")
            }
        }
    }

    func remove(_ url: String) {
        if progress[url] != nil { return cancel(url) }
        if AudioEngine.shared.currentKey == url { pendingDelete.insert(url) } // playing from it
        else { try? FileManager.default.removeItem(at: file(for: url)) }
        send(url, "removed")
    }

    /// The player moved on: delete files that were removed while it was playing them.
    func playerReleased() {
        for url in pendingDelete where AudioEngine.shared.currentKey != url {
            try? FileManager.default.removeItem(at: file(for: url))
            pendingDelete.remove(url)
        }
    }

    /// Everything downloaded or downloading, for the page to show.
    func list(_ urls: [String]) -> [[String: Any]] {
        urls.compactMap { url in
            if let p = progress[url] { return ["url": url, "state": "progress", "p": p] }
            if localFile(for: url) != nil { return ["url": url, "state": "done", "p": 1] }
            return nil
        }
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
        // the temporary file is gone once this returns: move it synchronously
        guard let url = downloadTask.taskDescription else { return }
        let ok = ((downloadTask.response as? HTTPURLResponse)?.statusCode ?? 200) < 400
        let dest = MainActor.assumeIsolated { self.file(for: url) }
        if ok {
            try? FileManager.default.removeItem(at: dest)
            try? FileManager.default.moveItem(at: location, to: dest)
        }
        MainActor.assumeIsolated {
            self.progress[url] = nil
            if ok { self.send(url, "done", p: 1) } else { self.send(url, "error", error: "HTTP \((downloadTask.response as? HTTPURLResponse)?.statusCode ?? 0)") }
        }
    }

    nonisolated func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask, didWriteData _: Int64, totalBytesWritten: Int64, totalBytesExpectedToWrite: Int64) {
        guard let url = downloadTask.taskDescription, totalBytesExpectedToWrite > 0 else { return }
        let p = Double(totalBytesWritten) / Double(totalBytesExpectedToWrite)
        MainActor.assumeIsolated {
            self.progress[url] = p
            // a few updates a second at most: the page may be frozen and these would queue up
            if Date().timeIntervalSince(self.lastSent[url] ?? .distantPast) > 0.5, UIApplication.shared.applicationState == .active {
                self.lastSent[url] = Date()
                self.send(url, "progress", p: p)
            }
        }
    }

    nonisolated func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        guard let error, let url = task.taskDescription else { return }
        let cancelled = (error as NSError).code == NSURLErrorCancelled
        MainActor.assumeIsolated {
            self.progress[url] = nil
            if !cancelled { self.send(url, "error", error: error.localizedDescription) }
        }
    }

    nonisolated func urlSessionDidFinishEvents(forBackgroundURLSession session: URLSession) {
        MainActor.assumeIsolated {
            self.backgroundCompletion?()
            self.backgroundCompletion = nil
        }
    }
}

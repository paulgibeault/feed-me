import CryptoKit
import Foundation
import UIKit

/// Episode downloads for listening without a connection. A background session keeps them going after the app
/// leaves the screen (iOS finishes them and wakes the app).
///
/// A download belongs to an episode `key` the page chooses (its article id), not to the audio URL: some feeds hand
/// out a new signed URL on every refresh, and the download must survive that. Files live in Application
/// Support/Episodes, named by a hash of the key plus the extension of what the server actually sent.
@MainActor
final class Downloads: NSObject {
    static let shared = Downloads()

    /// (state) → the page: key, state ("progress" | "done" | "error" | "removed"), p (0…1), error
    var onEvent: (([String: Any]) -> Void)?
    /// Set by the app delegate when iOS relaunches the app to finish background downloads.
    var backgroundCompletion: (() -> Void)?

    private static let sessionID = "dev.garage.feedme.downloads"
    private static let pendingKey = "feedme.downloads.pendingDelete"
    private static let indexKey = "feedme.downloads.index2" // key → [finished at (ms), bytes]
    private lazy var session: URLSession = {
        let c = URLSessionConfiguration.background(withIdentifier: Self.sessionID)
        c.sessionSendsLaunchEvents = true
        c.isDiscretionary = false
        c.httpShouldSetCookies = false
        c.httpCookieAcceptPolicy = .never
        c.httpAdditionalHeaders = ["User-Agent": NativeFetch.userAgent]
        return URLSession(configuration: c, delegate: self, delegateQueue: .main)
    }()
    private var progress: [String: Double] = [:]  // key → 0…1 while downloading
    private var cancelled: Set<String> = []       // a finish that races a cancel is thrown away
    private var upgraded: Set<String> = []        // asked for over https in place of an http address
    private var lastSent: [String: Date] = [:]
    private var index: [String: [Double]] {
        get { UserDefaults.standard.dictionary(forKey: Self.indexKey) as? [String: [Double]] ?? [:] }
        set { UserDefaults.standard.set(newValue, forKey: Self.indexKey) }
    }
    /// Removed while the player had them open: deleted once it lets go. Kept on disk, so a kill doesn't resurrect them.
    private var pendingDelete: Set<String> {
        get { Set(UserDefaults.standard.stringArray(forKey: Self.pendingKey) ?? []) }
        set { UserDefaults.standard.set(Array(newValue), forKey: Self.pendingKey) }
    }
    private var tasksLoaded: Task<Void, Never>?
    private var loaded = false // tasksLoaded is done
    private var afterLoad: [() -> Void] = [] // start and remove asked for before then, in order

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
        for key in pendingDelete { deleteFiles(key) }
        pendingDelete = []
        adoptUnindexedFiles()
        // pick up downloads that were running when the app last quit (answers to the page wait for this)
        tasksLoaded = Task {
            for t in await session.allTasks where t.state == .running || t.state == .suspended {
                if let k = t.taskDescription { progress[k] = t.progress.fractionCompleted }
            }
            loaded = true
            let waiting = afterLoad
            afterLoad = []
            waiting.forEach { $0() }
        }
    }

    /// Files with no index entry (from an older build, keyed differently) are listed under "orphan:<name>" so the
    /// page's clean-up, which matches keys to episodes, removes them.
    private func adoptUnindexedFiles() {
        var idx = index
        let known = Set(idx.keys.map(hash))
        for f in (try? FileManager.default.contentsOfDirectory(at: dir, includingPropertiesForKeys: [.fileSizeKey])) ?? [] {
            let h = f.deletingPathExtension().lastPathComponent
            guard !known.contains(h) else { continue }
            let bytes = (try? f.resourceValues(forKeys: [.fileSizeKey]).fileSize).flatMap { $0 } ?? 0
            idx["orphan:" + h] = [0, Double(bytes)]
        }
        index = idx
    }

    // MARK: files

    private func hash(_ key: String) -> String {
        if key.hasPrefix("orphan:") { return String(key.dropFirst(7)) }
        return SHA256.hash(data: Data(key.utf8)).prefix(16).map { String(format: "%02x", $0) }.joined()
    }

    private func files(for key: String) -> [URL] {
        let h = hash(key) + "."
        return ((try? FileManager.default.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil)) ?? [])
            .filter { $0.lastPathComponent.hasPrefix(h) }
    }

    private func deleteFiles(_ key: String) {
        for f in files(for: key) { try? FileManager.default.removeItem(at: f) }
        index[key] = nil
    }

    /// The downloaded file for an episode, if there is one.
    func localFile(for key: String) -> URL? {
        pendingDelete.contains(key) ? nil : files(for: key).first
    }

    /// AVFoundation goes by a local file's extension, so it comes from what the server sent, not the episode URL.
    /// nil = not audio (an error or login page answered with 200).
    nonisolated private static func audioExtension(_ r: URLResponse?, url: URL?) -> String? {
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
            for name in [r?.suggestedFilename, url?.lastPathComponent] {
                if let e = name.map({ ($0 as NSString).pathExtension.lowercased() }), known.contains(e) { return e }
            }
            return "mp3"
        }
    }

    /// Some hosts label real audio as text: look at the first bytes before refusing it.
    nonisolated private static func sniff(_ file: URL) -> String? {
        guard let h = try? FileHandle(forReadingFrom: file), let b = try? h.read(upToCount: 12), b.count >= 12 else { return nil }
        try? h.close()
        let bytes = [UInt8](b)
        if bytes.starts(with: Array("ID3".utf8)) || (bytes[0] == 0xFF && bytes[1] & 0xE0 == 0xE0) { return "mp3" }
        if Array(bytes[4..<8]) == Array("ftyp".utf8) { return "m4a" }
        if bytes.starts(with: Array("OggS".utf8)) { return "ogg" }
        if bytes.starts(with: Array("RIFF".utf8)) { return "wav" }
        return nil
    }

    // MARK: commands from the page

    /// Runs `f` once the downloads still running from before launch are known (at once after that): `start` could
    /// otherwise begin a second download of one already running, and `remove` miss one, which then writes its file back.
    private func whenLoaded(_ f: @escaping () -> Void) {
        if loaded { f() } else { afterLoad.append(f) }
    }

    /// `wifiOnly` waits for Wi-Fi rather than using mobile data.
    func start(key: String, url: String, wifiOnly: Bool = false) {
        whenLoaded { [self] in startNow(key: key, url: url, wifiOnly: wifiOnly) }
    }

    private func startNow(key: String, url: String, wifiOnly: Bool) {
        if pendingDelete.contains(key), AudioEngine.shared.currentKey == key, let f = files(for: key).first {
            pendingDelete.remove(key) // removed and re-added while playing: the file is still there
            if index[key] == nil { index[key] = [Date().timeIntervalSince1970 * 1000, Double((try? f.resourceValues(forKeys: [.fileSizeKey]).fileSize).flatMap { $0 } ?? 0)] }
            return send(key, "done", p: 1)
        }
        guard localFile(for: key) == nil, progress[key] == nil, let original = URL(string: url), original.isWebURL else { return }
        cancelled.remove(key)
        let u = original.upgradedToHTTPS // no plain http to the internet (HTTPS.swift)
        if u != original { upgraded.insert(key) } else { upgraded.remove(key) }
        var req = URLRequest(url: OfflineGuard.url(u)) // (the self-tests' no-internet mode, Debug)
        req.allowsCellularAccess = !wifiOnly
        req.allowsExpensiveNetworkAccess = !wifiOnly
        let task = session.downloadTask(with: req)
        task.taskDescription = key
        progress[key] = 0
        task.resume()
        send(key, "progress", p: 0)
    }

    func remove(_ key: String) {
        whenLoaded { [self] in removeNow(key) }
    }

    private func removeNow(_ key: String) {
        if progress[key] != nil {
            cancelled.insert(key)
            progress[key] = nil
            session.getAllTasks { tasks in tasks.filter { $0.taskDescription == key }.forEach { $0.cancel() } }
        } else if AudioEngine.shared.currentKey == key, localFile(for: key) != nil {
            pendingDelete.insert(key) // playing from it
        } else {
            deleteFiles(key)
        }
        send(key, "removed")
    }

    /// The player moved on: delete files that were removed while it was playing them.
    func playerReleased() {
        for key in pendingDelete where AudioEngine.shared.currentKey != key {
            deleteFiles(key)
            pendingDelete.remove(key)
        }
    }

    /// The state of these episodes' downloads, for the page to show.
    func list(_ keys: [String]) async -> [[String: Any]] {
        await tasksLoaded?.value
        return keys.compactMap { key in
            if let p = progress[key] { return ["key": key, "state": "progress", "p": p] }
            if localFile(for: key) != nil { return ["key": key, "state": "done", "p": 1] }
            return nil
        }
    }

    /// Every finished download (for clean-up and the space limit): key, at (ms), bytes; plus how many are running.
    func all() async -> [String: Any] {
        await tasksLoaded?.value
        let pending = pendingDelete
        var out: [[String: Any]] = []
        for (key, v) in index where !pending.contains(key) {
            guard let f = files(for: key).first else { index[key] = nil; continue }
            let bytes = (try? f.resourceValues(forKeys: [.fileSizeKey]).fileSize).flatMap { $0 } ?? Int(v.last ?? 0)
            out.append(["key": key, "at": v.first ?? 0, "bytes": bytes])
        }
        return ["done": out, "running": Array(progress.keys)]
    }

    private func send(_ key: String, _ state: String, p: Double? = nil, error: String? = nil) {
        var d: [String: Any] = ["key": key, "state": state]
        if let p { d["p"] = p }
        if let error { d["error"] = error }
        onEvent?(d)
    }
}

extension Downloads: URLSessionDownloadDelegate {
    nonisolated func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask, didFinishDownloadingTo location: URL) {
        // the temporary file is gone once this returns: move it synchronously (delegate queue is main)
        guard let key = downloadTask.taskDescription else { return }
        let status = (downloadTask.response as? HTTPURLResponse)?.statusCode ?? 200
        let ext = Self.audioExtension(downloadTask.response, url: downloadTask.originalRequest?.url) ?? Self.sniff(location)
        MainActor.assumeIsolated {
            progress[key] = nil
            if cancelled.remove(key) != nil { return } // cancelled while it finished
            guard status < 400, let ext else {
                return send(key, "error", error: status >= 400 ? "HTTP \(status)" : "Not an audio file")
            }
            // never swap a file out from under the player
            if AudioEngine.shared.currentKey == key, localFile(for: key) != nil { return send(key, "done", p: 1) }
            deleteFiles(key)
            do {
                let dest = dir.appendingPathComponent(hash(key) + "." + ext)
                try FileManager.default.moveItem(at: location, to: dest)
                let bytes = (try? dest.resourceValues(forKeys: [.fileSizeKey]).fileSize).flatMap { $0 } ?? 0
                index[key] = [Date().timeIntervalSince1970 * 1000, Double(bytes)]
                send(key, "done", p: 1)
            } catch {
                send(key, "error", error: error.localizedDescription)
            }
        }
    }

    nonisolated func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask, didWriteData _: Int64, totalBytesWritten: Int64, totalBytesExpectedToWrite: Int64) {
        guard let key = downloadTask.taskDescription, totalBytesExpectedToWrite > 0 else { return }
        let p = Double(totalBytesWritten) / Double(totalBytesExpectedToWrite)
        MainActor.assumeIsolated {
            guard !cancelled.contains(key) else { return }
            progress[key] = p
            // a few updates a second at most: the page may be frozen and these would queue up
            if Date().timeIntervalSince(lastSent[key] ?? .distantPast) > 0.5, UIApplication.shared.applicationState == .active {
                lastSent[key] = Date()
                send(key, "progress", p: p)
            }
        }
    }

    nonisolated func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        guard let error, let key = task.taskDescription else { return }
        let wasCancel = (error as NSError).code == NSURLErrorCancelled
        MainActor.assumeIsolated {
            progress[key] = nil
            let message = HTTPSOnly.message(for: error, upgraded: upgraded.remove(key) != nil) ?? error.localizedDescription
            if cancelled.remove(key) == nil, !wasCancel { send(key, "error", error: message) }
        }
    }

    nonisolated func urlSessionDidFinishEvents(forBackgroundURLSession session: URLSession) {
        MainActor.assumeIsolated {
            backgroundCompletion?()
            backgroundCompletion = nil
        }
    }
}

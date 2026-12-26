import UIKit

// The bridge's per-area handlers (#50). Bridge.swift routes each call here by its method's prefix; HAAuth
// (Auth.swift) answers `auth.*` and `ha.*` itself.

/// `audio.*`: the native player (AudioEngine) and its video (NativeVideo).
@MainActor
final class AudioBridge: BridgeHandler {
    private let video: NativeVideo
    private let lifecycle: AppLifecycle
    private let pageURL: () -> URL?

    init(video: NativeVideo, lifecycle: AppLifecycle, pageURL: @escaping () -> URL?) {
        self.video = video
        self.lifecycle = lifecycle
        self.pageURL = pageURL
    }

    func handle(_ method: String, _ args: BridgeArgs, _ reply: @escaping BridgeReply) -> Bool {
        let audio = AudioEngine.shared
        switch method {
        case "audio.load":
            guard let s = args["url"] as? String, let u = URL(string: s), u.isWebURL else { reply(nil, "Bad URL"); return true }
            // `dl` is the episode's download key (its article id), so a saved file is found even if the URL changed
            reply(audio.load(url: u, key: args["dl"] as? String ?? s, gen: args.int("gen"), at: args.num("at"), rate: Float(args.num("rate") > 0 ? args.num("rate") : 1),
                             restore: args["restore"] as? Bool ?? false, video: args["video"] as? Bool ?? false), nil)
        case "audio.sleep":
            let endOfTrack = args["endOfTrack"] as? Bool ?? false
            if endOfTrack {
                audio.setSleepAtEnd(true)
            } else {
                audio.setSleepAtEnd(false)
                audio.sleep(after: args.num("secs"))
            }
            reply(true, nil)
        case "audio.queue":
            let rawItems = args["items"] as? [[String: Any]] ?? []
            var items: [AudioEngine.QueuedItem] = []
            items.reserveCapacity(rawItems.count)
            for raw in rawItems {
                guard let id = raw["id"] as? String, !id.isEmpty,
                      let s = raw["url"] as? String, let u = URL(string: s), u.isWebURL else { continue }
                let rawAt = (raw["at"] as? NSNumber)?.doubleValue ?? 0
                let at = rawAt.isFinite && rawAt >= 0 ? rawAt : 0
                let rawRate = (raw["rate"] as? NSNumber)?.doubleValue ?? 1
                let rate: Float = rawRate.isFinite && rawRate > 0 ? Float(rawRate) : 1
                let rawOff = (raw["syncOffset"] as? NSNumber)?.doubleValue ?? 0
                let syncOffset = rawOff.isFinite ? rawOff : 0
                let art = (raw["art"] as? String).flatMap { $0.isEmpty ? nil : URL(string: $0, relativeTo: pageURL())?.absoluteString }
                let ytArticleId = (raw["ytArticleId"] as? String).flatMap { $0.isEmpty ? nil : $0 }
                let ytVideoId = (raw["ytVideoId"] as? String).flatMap { $0.isEmpty ? nil : $0 }
                items.append(AudioEngine.QueuedItem(
                    id: id,
                    url: u,
                    title: raw["title"] as? String ?? "",
                    show: raw["show"] as? String ?? "",
                    art: art,
                    at: at,
                    rate: rate,
                    video: raw["video"] as? Bool ?? false,
                    ytArticleId: ytArticleId,
                    ytVideoId: ytVideoId,
                    syncOffset: syncOffset
                ))
            }
            audio.setQueue(items, autoplay: args["autoplay"] as? Bool ?? true, sleepAtEnd: args["sleepAtEnd"] as? Bool ?? false)
            reply(true, nil)
        case "audio.remoteNext":
            audio.setRemoteNextEnabled(args["enabled"] as? Bool ?? false)
            reply(true, nil)
        case "audio.ackFinished":
            audio.ackFinished(args["ids"] as? [String] ?? [])
            reply(true, nil)
        case "audio.play": audio.play(); reply(true, nil)
        case "audio.pause": audio.pause(); reply(true, nil)
        case "audio.seek": audio.seek(to: args.num("t")); reply(true, nil)
        case "audio.rate": audio.setRate(Float(args.num("r") > 0 ? args.num("r") : 1)); reply(true, nil)
        case "audio.yield": audio.setWebVideoActive(args["active"] as? Bool ?? false); reply(true, nil)
        case "audio.video":
            video.present(play: args["play"] as? Bool ?? true)
            reply(true, nil)
        case "audio.meta":
            audio.setMeta(title: args["title"] as? String ?? "", artist: args["artist"] as? String ?? "",
                          art: (args["art"] as? String).flatMap { $0.isEmpty ? nil : URL(string: $0, relativeTo: pageURL())?.absoluteString })
            reply(true, nil)
        case "audio.unload":
            video.dismiss()
            audio.unload(); reply(true, nil)
        case "audio.state":
            lifecycle.playerReady = true
            reply(audio.state(), nil)
            lifecycle.flushPendingForegroundPayload()
        default: return false
        }
        return true
    }
}

/// `doctor.*`: Stream Doctor's log, and the page's video and its pair for Pocket Handoff.
@MainActor
final class DoctorBridge: BridgeHandler {
    private let lifecycle: AppLifecycle
    init(lifecycle: AppLifecycle) { self.lifecycle = lifecycle }

    func handle(_ method: String, _ args: BridgeArgs, _ reply: @escaping BridgeReply) -> Bool {
        switch method {
        case "doctor.sync":
            lifecycle.playerReady = true
            PocketHandoff.shared.syncFromPage(args.raw)
            lifecycle.flushPendingForegroundPayload()
            reply(true, nil)
        case "doctor.log":
            reply(StreamDoctor.shared.snapshot(), nil)
        case "doctor.clear":
            StreamDoctor.shared.clearLog()
            reply(true, nil)
        case "doctor.reset":
            StreamDoctor.shared.resetAll()
            reply(true, nil)
        case "doctor.note":
            StreamDoctor.shared.record(args["tag"] as? String ?? "web", args["detail"] as? String ?? "")
            reply(true, nil)
        default: return false
        }
        return true
    }
}

/// `download.*`: episodes saved for offline (Downloads).
@MainActor
final class DownloadsBridge: BridgeHandler {
    func handle(_ method: String, _ args: BridgeArgs, _ reply: @escaping BridgeReply) -> Bool {
        switch method {
        case "download.start":
            guard let k = args["key"] as? String, let u = args["url"] as? String else { reply(nil, "Bad download"); return true }
            Downloads.shared.start(key: k, url: u, wifiOnly: args["wifiOnly"] as? Bool ?? false)
            reply(true, nil)
        case "download.remove":
            guard let k = args["key"] as? String else { reply(nil, "Bad download"); return true }
            Downloads.shared.remove(k)
            reply(true, nil)
        case "download.list":
            let keys = args["keys"] as? [String] ?? []
            Task { reply(await Downloads.shared.list(keys), nil) }
        case "download.all":
            Task { reply(await Downloads.shared.all(), nil) }
        default: return false
        }
        return true
    }
}

/// `image.*` and `icon.*`: pictures and site icons saved for offline (ImageStore).
@MainActor
final class MediaBridge: BridgeHandler {
    func handle(_ method: String, _ args: BridgeArgs, _ reply: @escaping BridgeReply) -> Bool {
        switch method {
        case "icon.save": // a site's icon, from the site itself (the page finds it; see findIcon in app.js)
            guard let s = args["url"] as? String, let u = URL(string: s), u.isWebURL else { reply(nil, "Bad URL"); return true }
            Task {
                do { reply(try await ImageStore.shared.saveIcon(u, fresh: args["fresh"] as? Bool ?? false), nil) }
                catch { reply(nil, error.localizedDescription) }
            }
        case "image.save":
            guard let s = args["url"] as? String, let u = URL(string: s), u.isWebURL else { reply(nil, "Bad URL"); return true }
            Task {
                do { reply(try await ImageStore.shared.save(u), nil) }
                catch { reply(nil, error.localizedDescription) }
            }
        case "image.prune": ImageStore.shared.prune(olderThan: max(1, args.num("days"))); reply(true, nil)
        default: return false
        }
        return true
    }
}

/// `fetch` and `net`: the page's requests, made natively (NativeFetch), and the network's state (NetState).
@MainActor
final class NetBridge: BridgeHandler {
    func handle(_ method: String, _ args: BridgeArgs, _ reply: @escaping BridgeReply) -> Bool {
        switch method {
        case "fetch":
            guard let s = args["url"] as? String, let u = URL(string: s) else { reply(nil, "Bad URL"); return true }
            let timeout = args.num("timeout") > 0 ? args.num("timeout") : 20
            Task {
                do { reply(try await NativeFetch.fetch(u, timeout: timeout, binary: args["binary"] as? Bool ?? false), nil) }
                catch { reply(nil, (error as NSError).code == NSURLErrorTimedOut ? "Timed out" : error.localizedDescription) }
            }
        case "net": reply(NetState.shared.state, nil)
        default: return false
        }
        return true
    }
}

/// The app around the page: `app.keepAlive`, `openApp`, `share`, `haptic`, `theme` and `announce`.
@MainActor
final class AppBridge: BridgeHandler {
    private weak var host: BridgeHost?
    private var syncTask: UIBackgroundTaskIdentifier = .invalid // app.keepAlive: a sync finishing as the app leaves
    private var syncTaskEnd: DispatchWorkItem?

    init(host: BridgeHost?) { self.host = host }

    func handle(_ method: String, _ args: BridgeArgs, _ reply: @escaping BridgeReply) -> Bool {
        switch method {
        case "app.keepAlive": keepAlive(args["on"] as? Bool ?? false); reply(true, nil)
        case "openApp": // Universal Link handoff to a native app (e.g. YouTube), falling back to a Safari sheet
            guard let s = args["url"] as? String, let u = URL(string: s), u.isWebURL else {
                reply(nil, "Bad URL"); return true
            }
            openInAppOrSafari(u, reply: reply)
        case "share": // web links only (an article's link)
            guard let s = args["url"] as? String, let u = URL(string: s), u.isWebURL else { reply(nil, "Bad URL"); return true }
            share(u, title: args["title"] as? String ?? "")
            reply(true, nil)
        case "haptic":
            switch args["style"] as? String {
            case "success": UINotificationFeedbackGenerator().notificationOccurred(.success)
            case "selection": UISelectionFeedbackGenerator().selectionChanged()
            case "medium": UIImpactFeedbackGenerator(style: .medium).impactOccurred()
            default: UIImpactFeedbackGenerator(style: .light).impactOccurred()
            }
            reply(true, nil)
        case "theme": // the page's theme: the status bar (and the system's sheets) follow it; Auto follows the iPhone
            host?.setPageStyle(args["style"] as? String == "dark" ? .dark : args["style"] as? String == "light" ? .light : .unspecified)
            reply(true, nil)
        case "announce": // a message for VoiceOver (a toast), spoken by iOS itself
            if let t = args["text"] as? String, !t.isEmpty, UIAccessibility.isVoiceOverRunning {
                UIAccessibility.post(notification: .announcement, argument: t)
            }
            reply(true, nil)
        default: return false
        }
        return true
    }

    /// app.keepAlive: the page's sync on leaving (with changes to send) holds the app awake until it's done, at most
    /// 25 s (iOS gives about 30), so the write isn't cut off as the app is suspended (#59).
    private func keepAlive(_ on: Bool) {
        syncTaskEnd?.cancel(); syncTaskEnd = nil
        if on {
            if syncTask == .invalid {
                syncTask = UIApplication.shared.beginBackgroundTask(withName: "FeedMeSync") { [weak self] in
                    MainActor.assumeIsolated { self?.keepAlive(false) }
                }
            }
            let end = DispatchWorkItem { [weak self] in MainActor.assumeIsolated { self?.keepAlive(false) } }
            syncTaskEnd = end
            DispatchQueue.main.asyncAfter(deadline: .now() + 25, execute: end)
        } else if syncTask != .invalid {
            UIApplication.shared.endBackgroundTask(syncTask)
            syncTask = .invalid
        }
    }

    /// Tries a Universal Link first (e.g. opening YouTube at the current timestamp in the YouTube app); if no app
    /// handles the link, opens it in the usual Safari sheet instead.
    private func openInAppOrSafari(_ url: URL, reply: @escaping BridgeReply) {
        UIApplication.shared.open(url, options: [.universalLinksOnly: true]) { [weak self] opened in
            if opened {
                reply(["app": true], nil)
            } else {
                self?.host?.openExternal(url)
                reply(["app": false], nil)
            }
        }
    }

    /// The system share sheet for an article's link (the page's Share button), with its title as the subject in Mail.
    private func share(_ url: URL, title: String) {
        guard let host else { return }
        let sheet = UIActivityViewController(activityItems: [ShareLink(url: url, title: title)], applicationActivities: nil)
        sheet.popoverPresentationController?.sourceView = host.view
        host.presenter.present(sheet, animated: true)
    }

    private final class ShareLink: NSObject, UIActivityItemSource {
        let url: URL, title: String
        init(url: URL, title: String) { self.url = url; self.title = title }
        func activityViewControllerPlaceholderItem(_ c: UIActivityViewController) -> Any { url }
        func activityViewController(_ c: UIActivityViewController, itemForActivityType t: UIActivity.ActivityType?) -> Any? { url }
        func activityViewController(_ c: UIActivityViewController, subjectForActivityType t: UIActivity.ActivityType?) -> String { title }
    }
}

/// `intents.*` and `widget.*`: Siri, Shortcuts and the widgets (Shortcuts.swift).
@MainActor
final class ShortcutsBridge: BridgeHandler {
    func handle(_ method: String, _ args: BridgeArgs, _ reply: @escaping BridgeReply) -> Bool {
        Shortcuts.handle(method, args.raw, reply)
    }
}

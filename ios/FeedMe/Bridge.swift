import UIKit
import WebKit

/// The page's `window.native` bridge (bridge.js), on the native side (#50).
///
/// WebViewController receives each call, checks that it comes from Feed Me's own page (main frame, feedme-app://app:
/// `isFeedMe`), and hands it to `Bridge.dispatch`. That finds the area's handler by the method's prefix (the part
/// before the first dot, or the whole name) and lets it answer. Every handler has the same shape: it answers and
/// returns true, or returns false if the method isn't one of its own, and the page gets "Unknown method".
///
/// The areas: `audio.*` (AudioBridge), `doctor.*` (DoctorBridge), `download.*` (DownloadsBridge), `image.*` and
/// `icon.*` (MediaBridge), `fetch` and `net` (NetBridge), `app.*`, `openApp`, `share`, `haptic`, `theme` and
/// `announce` (AppBridge), `auth.*` and `ha.*` (HAAuth, Auth.swift), `intents.*` and `widget.*` (Shortcuts).
typealias BridgeReply = (Any?, String?) -> Void

/// What the page sent with a call.
struct BridgeArgs {
    let raw: [String: Any]
    subscript(_ k: String) -> Any? { raw[k] }
    // NaN and ∞ from the page → 0: Int(_:) traps on them (and on numbers too large for an Int, hence int())
    func num(_ k: String) -> Double { let d = (raw[k] as? NSNumber)?.doubleValue ?? 0; return d.isFinite ? d : 0 }
    func int(_ k: String) -> Int { let d = num(k); return abs(d) < 1e15 ? Int(d) : 0 }
}

@MainActor
protocol BridgeHandler: AnyObject {
    /// Answers `method` (through `reply`, now or later) and returns true; false if `method` isn't this handler's.
    func handle(_ method: String, _ args: BridgeArgs, _ reply: @escaping BridgeReply) -> Bool
}

/// The view controller that hosts the page, as the handlers need it: sheets, links, the theme, and a reload.
@MainActor
protocol BridgeHost: UIViewController {
    /// A web page outside the app, in a Safari sheet (or Mail, for mailto:).
    func openExternal(_ url: URL)
    /// The page's theme (bridge `theme`): the window's light or dark style follows it.
    func setPageStyle(_ style: UIUserInterfaceStyle)
    /// Reloads the page with the bridge script built again, for `window.native` values that are fixed when the page
    /// loads (`ha`, after Home Assistant's address changes).
    func reloadWithFreshBridge()
}

extension BridgeHost {
    /// Where a sheet is presented from: over whatever is already up (the video player, a Safari sheet).
    var presenter: UIViewController { presentedViewController ?? self }
}

@MainActor
final class Bridge {
    private var handlers: [String: BridgeHandler] = [:]

    /// `pageURL`: the page's address now (a relative picture address in `audio.meta` is resolved against it).
    init(host: BridgeHost, video: NativeVideo, lifecycle: AppLifecycle, pageURL: @escaping () -> URL?) {
        HAAuth.shared.host = host
        let app = AppBridge(host: host)
        let media = MediaBridge(), net = NetBridge(), shortcuts = ShortcutsBridge()
        let audio = AudioBridge(video: video, lifecycle: lifecycle, pageURL: pageURL)
        handlers = [
            "audio": audio,
            "doctor": DoctorBridge(lifecycle: lifecycle),
            "download": DownloadsBridge(),
            "image": media, "icon": media,
            "fetch": net, "net": net,
            "app": app, "openApp": app, "share": app, "haptic": app, "theme": app, "announce": app,
            "auth": HAAuth.shared, "ha": HAAuth.shared,
            "intents": shortcuts, "widget": shortcuts,
        ]
    }

    /// One call from the page (already checked to come from Feed Me's own page).
    func dispatch(_ method: String, _ args: [String: Any], _ reply: @escaping BridgeReply) {
        let area = method.split(separator: ".", maxSplits: 1, omittingEmptySubsequences: false).first.map(String.init) ?? method
        if handlers[area]?.handle(method, BridgeArgs(raw: args), reply) != true {
            reply(nil, "Unknown method \(method)")
        }
    }

    /// Native events for the page (`window.native.on(…)`): the player, Stream Doctor, downloads, intents and the
    /// network. `emit` sends one to the page; `hasPage` says whether a page is there to hear it.
    static func connectEvents(emit: @escaping (String, [String: Any]) -> Void, hasPage: @escaping () -> Bool) {
        AudioEngine.shared.onEvent = { type, state in emit("audio", ["type": type].merging(state) { a, _ in a }) }
        StreamDoctor.shared.onEvent = { state in emit("doctor", state) }
        Downloads.shared.onEvent = { state in emit("download", state) }
        IntentInbox.shared.deliver = { x in emit("intent", x) } // Siri, Shortcuts, links (Shortcuts.swift)
        _ = NetState.shared // start watching the network now, so the first answer isn't a guess
        _ = StreamDoctor.shared // start the network watch and the flight recorder before any playback begins
        // the network came back or changed: the page sends what waits (sync's outbox, the Home outbox)
        NotificationCenter.default.addObserver(forName: NetState.changed, object: nil, queue: .main) { _ in
            MainActor.assumeIsolated { if hasPage() { emit("net", NetState.shared.state) } }
        }
    }

    /// The bridge (bridge.js) with what the page reads from `window.native` filled in: what the app can do (`caps`),
    /// Home Assistant's address, the app's version. Injected at document start, main frame only.
    static func userScript() -> WKUserScript {
        WKUserScript(source: script(), injectionTime: .atDocumentStart, forMainFrameOnly: true)
    }

    static func script() -> String {
        let url = Bundle.main.url(forResource: "bridge", withExtension: "js")!
        var info: [String: Any] = [
            "caps": ["audio", "video", "doctor", "openApp", "fetch", "download", "images", "auth", "icons", "share", "haptics", "announce", "theme", "keepAlive", "queue"],
            "ha": HAAuth.shared.haURL ?? NSNull(), // Home Assistant's address, null until it's connected (Auth.swift)
            "bridge": 1,
            "app": Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "",
        ]
        info["caps"] = (info["caps"] as? [String] ?? []) + Shortcuts.caps // Siri, Shortcuts, widgets (Shortcuts.swift)
        #if DEBUG
        info["debug"] = true // a Debug build: the page's Connect takes a loopback http address (the mocks), as normalize does
        // another copy of the YouTube player page (site/yt.html), e.g. -ytWrapper http://localhost:8612/yt.html
        if let s = UserDefaults.standard.string(forKey: "ytWrapper") { info["ytWrapper"] = s }
        #endif
        let json = String(data: try! JSONSerialization.data(withJSONObject: info), encoding: .utf8)!
        return try! String(contentsOf: url, encoding: .utf8).replacingOccurrences(of: "__INFO__", with: json)
    }
}

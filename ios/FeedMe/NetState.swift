import Foundation
import Network

/// Whether the phone is on Wi-Fi (or another unmetered connection), for "download only on Wi-Fi",
/// and network path transitions for `StreamDoctor` (e.g. Wi-Fi → cellular handoff recovery).
///
/// Listening for changes (#50): any number of listeners observe `NetState.changed` (NotificationCenter, on the main
/// queue; `userInfo` has the `state` and the interface `kind`), as StreamDoctor and the page's sync (Bridge) do.
final class NetState: @unchecked Sendable {
    static let shared = NetState()
    /// Posted on the main queue whenever the active network path or interface kind changes. userInfo: `stateKey`
    /// ([String: Bool], as `state`) and `kindKey` (String, as `interfaceKind`).
    static let changed = Notification.Name("FeedMeNetChanged")
    static let stateKey = "state", kindKey = "kind"
    private let monitor = NWPathMonitor()
    private var path: NWPath?
    private let lock = NSLock()

    private init() {
        monitor.pathUpdateHandler = { [weak self] p in
            guard let self else { return }
            let changed: Bool = self.lock.withLock {
                let prev = self.path
                self.path = p
                return prev == nil || prev?.status != p.status
                    || Self.kind(for: prev) != Self.kind(for: p)
                    || prev?.isExpensive != p.isExpensive
            }
            if changed {
                let st = self.state
                let k = Self.kind(for: p)
                DispatchQueue.main.async {
                    NotificationCenter.default.post(name: Self.changed, object: nil, userInfo: [Self.stateKey: st, Self.kindKey: k])
                }
            }
        }
        monitor.start(queue: DispatchQueue(label: "feedme.network"))
    }

    /// online, and unmetered (Wi-Fi or wired; not mobile data, a personal hotspot or Low Data Mode)
    var state: [String: Bool] {
        let p = lock.withLock { path }
        let online = p?.status == .satisfied
        return ["online": online, "unmetered": online && !(p?.isExpensive ?? true) && !(p?.isConstrained ?? false)]
    }

    var interfaceKind: String {
        Self.kind(for: lock.withLock { path })
    }

    private static func kind(for p: NWPath?) -> String {
        guard let p, p.status == .satisfied else { return "offline" }
        if p.usesInterfaceType(.wifi) { return "wifi" }
        if p.usesInterfaceType(.cellular) { return "cellular" }
        if p.usesInterfaceType(.wiredEthernet) { return "wired" }
        return "other"
    }
}

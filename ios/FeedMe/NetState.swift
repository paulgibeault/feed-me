import Foundation
import Network

/// Whether the phone is on Wi-Fi (or another unmetered connection), for "download only on Wi-Fi".
final class NetState: @unchecked Sendable {
    static let shared = NetState()
    private let monitor = NWPathMonitor()
    private var path: NWPath?
    private let lock = NSLock()

    private init() {
        monitor.pathUpdateHandler = { [weak self] p in self?.lock.withLock { self?.path = p } }
        monitor.start(queue: DispatchQueue(label: "feedme.network"))
    }

    /// online, and unmetered (Wi-Fi or wired; not mobile data, a personal hotspot or Low Data Mode)
    var state: [String: Bool] {
        let p = lock.withLock { path }
        let online = p?.status == .satisfied
        return ["online": online, "unmetered": online && !(p?.isExpensive ?? true) && !(p?.isConstrained ?? false)]
    }
}

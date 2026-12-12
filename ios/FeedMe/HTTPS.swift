import Foundation

/// The app has no App Transport Security exception for the internet (see Info.plist): every remote address is asked
/// for over https. Feeds still name plenty of `http://` addresses, and nearly every one of those sites serves the same
/// thing over https, so each native network path upgrades the address first instead of failing.
/// Local-network names (unqualified, `*.local`, IP literals) are left alone: `NSAllowsLocalNetworking` lets them load
/// over plain http, which is what development (`serve.py`, the self-test's servers) relies on.
extension URL {
    /// The same address over https, unless it's already https, not a web address, or on the local network.
    var upgradedToHTTPS: URL {
        guard scheme?.lowercased() == "http", !isLocalNetwork,
              var c = URLComponents(url: self, resolvingAgainstBaseURL: false) else { return self }
        c.scheme = "https"
        if c.port == 80 { c.port = nil }
        return c.url ?? self
    }

    /// Hosts `NSAllowsLocalNetworking` exempts from ATS: unqualified names, `.local` names and IP addresses.
    var isLocalNetwork: Bool {
        guard let h = host?.lowercased().trimmingCharacters(in: CharacterSet(charactersIn: "[]")), !h.isEmpty else { return false }
        if !h.contains(".") || h.hasSuffix(".local") || h.contains(":") { return true } // unqualified, mDNS, IPv6
        return h.split(separator: ".").count == 4 && h.split(separator: ".").allSatisfy { UInt8($0) != nil } // IPv4
    }
}

enum HTTPSOnly {
    static let message = "This site only works over http, which the app doesn't allow"

    /// A clear message for a load that failed because the site needs plain http: ATS refused an http address
    /// (typically a redirect from https back to http), or an address the app upgraded has no working https.
    /// nil = some other failure; keep its own message.
    static func message(for error: Error?, upgraded: Bool) -> String? {
        guard var e = error.map({ $0 as NSError }) else { return nil }
        // AVFoundation wraps the network error
        while e.domain != NSURLErrorDomain, let inner = e.userInfo[NSUnderlyingErrorKey] as? NSError { e = inner }
        guard e.domain == NSURLErrorDomain else { return nil }
        let upgraded = upgraded || (e.userInfo[NSURLErrorFailingURLErrorKey] as? URL).map(UpgradeRedirects.shared.wasUpgraded) == true
        if e.code == NSURLErrorAppTransportSecurityRequiresSecureConnection { return message }
        guard upgraded else { return nil }
        switch e.code {
        case NSURLErrorSecureConnectionFailed, NSURLErrorServerCertificateUntrusted, NSURLErrorServerCertificateHasBadDate,
             NSURLErrorServerCertificateHasUnknownRoot, NSURLErrorServerCertificateNotYetValid, NSURLErrorClientCertificateRejected,
             NSURLErrorCannotConnectToHost:
            return message
        default: return nil
        }
    }

    /// The error with its message replaced when it's an http-only site (codes such as "Timed out" are kept otherwise).
    static func explain(_ error: Error, upgraded: Bool) -> Error {
        message(for: error, upgraded: upgraded).map { NativeFetch.FetchError($0) } ?? error
    }
}

/// Follows a redirect to an http address over https instead (ATS would refuse the http hop outright).
/// Background downloads and AVPlayer follow redirects themselves; there a hop to http fails with HTTPSOnly.message.
final class UpgradeRedirects: NSObject, URLSessionTaskDelegate {
    static let shared = UpgradeRedirects()
    private let lock = NSLock()
    private var targets: [URL] = [] // the last few redirects sent to https instead, so their failures can be explained

    func wasUpgraded(_ u: URL) -> Bool { lock.withLock { targets.contains(u) } }

    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest) async -> URLRequest? {
        guard let u = request.url, u.upgradedToHTTPS != u else { return request }
        var r = request
        r.url = u.upgradedToHTTPS
        lock.withLock { targets = Array((targets + [u.upgradedToHTTPS]).suffix(50)) }
        return r
    }
}

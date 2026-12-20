import Darwin
import Foundation

/// The app has no App Transport Security exception for the internet (see Info.plist): every remote address is asked
/// for over https. Feeds still name plenty of `http://` addresses, and nearly every one of those sites serves the same
/// thing over https, so each native network path upgrades the address first instead of failing.
/// Local-network names (unqualified, `*.local`, IP literals) are left alone: `NSAllowsLocalNetworking` lets them load
/// over plain http, which is what development (`ios/scripts/range_serve.py`, the self-test's servers) relies on.
extension URL {
    /// True only for http:// or https:// web addresses with a non-empty host.
    var isWebURL: Bool {
        let s = scheme?.lowercased()
        return (s == "https" || s == "http") && !(host?.isEmpty ?? true)
    }

    /// The same address over https, unless it's already https, not a web address, or on the local network.
    var upgradedToHTTPS: URL {
        guard scheme?.lowercased() == "http", !isLocalNetwork,
              var c = URLComponents(url: self, resolvingAgainstBaseURL: false) else { return self }
        c.scheme = "https"
        if c.port == 80 { c.port = nil }
        return c.url ?? self
    }

    private static func isPrivateIPv4(_ b0: UInt8, _ b1: UInt8) -> Bool {
        b0 == 127 || b0 == 10 || b0 == 0
            || (b0 == 192 && b1 == 168)
            || (b0 == 172 && (16...31).contains(b1))
            || (b0 == 169 && b1 == 254)
    }

    /// Genuine local-network / loopback / private hosts (unqualified names, `.local`, RFC1918, loopback, link-local, ULA).
    /// Public IPv4/IPv6 literals and public hostnames are NOT local network and still upgrade to https.
    var isLocalNetwork: Bool {
        guard let h = host?.lowercased().trimmingCharacters(in: CharacterSet(charactersIn: "[]")), !h.isEmpty else { return false }
        // Handle IPv6 literals BEFORE the no-dot unqualified check (public IPv6 literals contain no dots).
        if h.contains(":") {
            let clean = h.split(separator: "%", maxSplits: 1).first.map(String.init) ?? h
            var addr = in6_addr()
            guard inet_pton(AF_INET6, clean, &addr) == 1 else { return false }
            let b = withUnsafeBytes(of: &addr) { Array($0) }
            let allZeroPrefix10 = b[0..<10].allSatisfy { $0 == 0 }
            let allZeroPrefix15 = b[0..<15].allSatisfy { $0 == 0 }
            if allZeroPrefix15 && (b[15] == 0 || b[15] == 1) { return true } // :: or ::1
            if (b[0] & 0xfe) == 0xfc { return true } // fc00::/7 (ULA)
            if b[0] == 0xfe && (b[1] & 0xc0) == 0x80 { return true } // fe80::/10 (link-local)
            if allZeroPrefix10 && b[10] == 0xff && b[11] == 0xff { return Self.isPrivateIPv4(b[12], b[13]) } // ::ffff:a.b.c.d
            return false
        }
        if !h.contains(".") || h.hasSuffix(".local") { return true } // unqualified (localhost, mac), mDNS
        let labels = h.split(separator: ".", omittingEmptySubsequences: false)
        guard labels.count == 4 else { return false }
        let parts = labels.compactMap { UInt8($0) }
        guard parts.count == 4 else { return false }
        return Self.isPrivateIPv4(parts[0], parts[1])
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

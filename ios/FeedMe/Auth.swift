import AuthenticationServices
import CryptoKit
import UIKit
import WebKit

/// Home Assistant, optional: where it is (`haURL`, null until the person connects it), signing in with a native
/// web-auth sheet, and the session's tokens. The refresh token lives in the Keychain; the short-lived access token
/// only in memory, refreshed here before it expires. The page asks for a current access token (`auth.token`) for its
/// WebSocket, and sends its few REST calls through `ha.api` (a page on the app's own origin can't call HA: CORS).
///
/// Sign-in uses HA's IndieAuth rules (homeassistant/components/auth/indieauth.py): a redirect to `feedme://` is only
/// accepted if the client_id page, fetched by HA's server (first 10 kB, TLS verified), declares
/// `<link rel="redirect_uri" href="feedme://auth-callback">`. The public page below works for any HA with internet
/// access; HA's own copy of Feed Me (`<ha>/local/feed-me/`) also declares it, as a fallback.
@MainActor
final class HAAuth: NSObject, ASWebAuthenticationPresentationContextProviding {
    static let shared = HAAuth()

    static let redirectURI = "feedme://auth-callback"
    static let publicClientID = "https://paulgibeault.github.io/feed-me/"
    private static let haKey = "haURL"
    private static let clientIDKey = "haClientID" // override (development; e.g. -haClientID http://mac.local:8080/index.html)
    private static let keychainService = "dev.garage.feedme.ha"

    /// What the Keychain keeps: enough to get a new access token from the same HA as the same client.
    struct Session: Codable {
        var refresh: String
        var clientID: String
        var ha: String
        var revoke: Bool // revoke on sign-out (not for a session adopted from the hub, which still uses it)
    }

    private var session: Session?
    private var access: (token: String, expires: Date)?
    private var refreshing: Task<String, Error>?
    private var timer: Task<Void, Never>?
    private var authSession: ASWebAuthenticationSession?

    override init() {
        super.init()
        session = Self.loadSession()
        if let s = session, s.ha != haURL {
            // The Keychain outlives the app but UserDefaults doesn't: with no (or another) HA address this is a sign-in
            // left from before the app was deleted and installed again. Deleting the app is how people start over,
            // and a session the page can't use (native.ha null) only breaks sync, so it ends here, as a sign-out would.
            // (Every path that changes haURL or the session keeps them in step, so nothing else leads here.)
            NSLog("FeedMe: dropping a Home Assistant sign-in left from an earlier install")
            clear()
            Task { await Self.revoke(s) }
        }
        #if DEBUG
        if UserDefaults.standard.string(forKey: "FeedMeAuthTest") != nil { resetForTest() } // the self-test starts with no HA
        #endif
    }

    var haURL: String? { UserDefaults.standard.string(forKey: Self.haKey) }
    var signedIn: Bool { session != nil }

    struct AuthError: LocalizedError {
        let errorDescription: String?
        let auth: Bool // the page treats these as "signed out"
        init(_ m: String, auth: Bool = false) { errorDescription = m; self.auth = auth }
    }

    // MARK: bridge

    /// Answers the page's `ha.*` and `auth.*` calls; false for anything else.
    func handle(_ method: String, _ args: [String: Any], _ web: WKWebView, _ reply: @escaping (Any?, String?) -> Void) -> Bool {
        guard method.hasPrefix("auth.") || method.hasPrefix("ha.") else { return false }
        Task {
            do {
                switch method {
                case "auth.state": reply(state(), nil)
                case "auth.signIn":
                    try await signIn(ha: args["ha"] as? String)
                    reply(try await tokenReply(force: false), nil)
                case "auth.token": reply(try await tokenReply(force: args["force"] as? Bool ?? false), nil)
                case "auth.signOut": await signOut(); reply(true, nil)
                case "auth.adopt":
                    let before = haURL
                    let adopted = try adopt(args)
                    reply(["adopted": adopted, "reload": haURL != before], nil)
                    if haURL != before { reloadPage(web) }
                case "ha.set":
                    let before = haURL
                    let url = try await setHA(args["url"] as? String)
                    reply(url ?? NSNull(), nil)
                    if url != before { reloadPage(web) }
                case "ha.api":
                    guard let path = args["path"] as? String else { throw AuthError("Bad request") }
                    reply(try await api(path: path, method: args["method"] as? String ?? "GET", body: args["body"]), nil)
                default: reply(nil, "Unknown method \(method)")
                }
            } catch let e as AuthError {
                reply(nil, (e.auth ? "AUTH: " : "") + (e.errorDescription ?? "Failed"))
            } catch {
                reply(nil, (error as NSError).code == NSURLErrorTimedOut ? "Timed out" : error.localizedDescription)
            }
        }
        return true
    }

    func state() -> [String: Any] {
        ["ha": haURL ?? NSNull(), "signedIn": session != nil, "clientId": session?.clientID ?? NSNull()]
    }

    private func tokenReply(force: Bool) async throws -> [String: Any] {
        let t = try await token(force: force)
        return ["access_token": t, "expires": (access?.expires.timeIntervalSince1970 ?? 0) * 1000]
    }

    /// `window.native.ha` is fixed when the page loads, so after HA changes the page reloads with the new bridge.
    private func reloadPage(_ web: WKWebView) {
        let uc = web.configuration.userContentController
        let others = uc.userScripts.filter { !$0.source.contains("messageHandlers.feedme") }
        uc.removeAllUserScripts()
        uc.addUserScript(WKUserScript(source: WebViewController.bridgeScript(), injectionTime: .atDocumentStart, forMainFrameOnly: true))
        others.forEach(uc.addUserScript)
        web.reload()
    }

    // MARK: where HA is

    /// "homeassistant.local" → "https://homeassistant.local"; keeps scheme, host and port only.
    static func normalize(_ raw: String) throws -> String {
        var s = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if !s.contains("://") { s = "https://" + s }
        guard let c = URLComponents(string: s), let scheme = c.scheme?.lowercased(), scheme == "https" || scheme == "http",
              let host = c.host?.lowercased(), !host.isEmpty else { throw AuthError("That isn't a web address") }
        return "\(scheme)://\(host.contains(":") ? "[\(host)]" : host)" + (c.port.map { ":\($0)" } ?? "")
    }

    /// Connects (checks that a Home Assistant answers there) or, with no address, disconnects. A different HA signs out.
    func setHA(_ raw: String?) async throws -> String? {
        guard let raw, !raw.trimmingCharacters(in: .whitespaces).isEmpty else {
            await signOut()
            UserDefaults.standard.removeObject(forKey: Self.haKey)
            return nil
        }
        let url = try Self.normalize(raw)
        var req = URLRequest(url: URL(string: url + "/auth/providers")!, timeoutInterval: 10)
        req.cachePolicy = .reloadIgnoringLocalCacheData
        do {
            let (data, r) = try await Self.http.data(for: req)
            guard (r as? HTTPURLResponse)?.statusCode == 200, (try? JSONSerialization.jsonObject(with: data)) != nil else {
                throw AuthError("\(url) doesn't look like Home Assistant")
            }
        } catch let e as AuthError { throw e } catch {
            throw AuthError("Couldn't reach Home Assistant at \(url): \(error.localizedDescription)")
        }
        if let s = session, s.ha != url { await signOut() }
        UserDefaults.standard.set(url, forKey: Self.haKey)
        return url
    }

    // MARK: sign-in

    /// The client_id HA will check: an override, else the first candidate whose page (as this phone sees it) declares
    /// our redirect, else the public page anyway (HA fetches it itself, and may well reach it when we can't).
    private func clientID(for ha: String) async -> String {
        if let o = UserDefaults.standard.string(forKey: Self.clientIDKey), !o.isEmpty { return o }
        for c in [Self.publicClientID, ha + "/local/feed-me/"] where await Self.declaresRedirect(c) { return c }
        return Self.publicClientID
    }

    private static func declaresRedirect(_ page: String) async -> Bool {
        guard let u = URL(string: page) else { return false }
        guard let (data, r) = try? await http.data(for: URLRequest(url: u, timeoutInterval: 6)),
              (r as? HTTPURLResponse)?.statusCode == 200 else { return false }
        // HA reads only the first 10 kB
        let head = String(decoding: data.prefix(10240), as: UTF8.self)
        return head.contains("rel=\"redirect_uri\"") && head.contains(redirectURI)
    }

    func signIn(ha: String?) async throws {
        // the address set in Settings, else (a page Home Assistant serves) the page's own HA
        guard let base = try haURL ?? ha.map({ try Self.normalize($0) }) else { throw AuthError("Connect Home Assistant first") }
        let client = await clientID(for: base)
        let verifier = Self.randomString(64)
        let challenge = Data(SHA256.hash(data: Data(verifier.utf8))).base64URL
        let state = Self.randomString(24)
        var c = URLComponents(string: base + "/auth/authorize")!
        c.queryItems = [
            .init(name: "response_type", value: "code"), .init(name: "client_id", value: client),
            .init(name: "redirect_uri", value: Self.redirectURI), .init(name: "state", value: state),
            .init(name: "code_challenge", value: challenge), .init(name: "code_challenge_method", value: "S256"),
        ]
        let callback = try await authorize(c.url!)
        let q = URLComponents(url: callback, resolvingAgainstBaseURL: false)?.queryItems ?? []
        func item(_ n: String) -> String? { q.first { $0.name == n }?.value }
        guard item("state") == state else { throw AuthError("Sign-in didn't come back from Home Assistant") }
        guard let code = item("code") else { throw AuthError(item("error_description") ?? item("error") ?? "Sign-in was cancelled") }

        var form = ["grant_type": "authorization_code", "code": code, "client_id": client, "code_verifier": verifier]
        var (status, json) = try await tokenRequest(base, form)
        // an HA whose sign-in page didn't pass the challenge on refuses a verifier it has nothing to check against
        if status == 400, (json["error_description"] as? String)?.contains("no code challenge") == true {
            form["code_verifier"] = nil
            (status, json) = try await tokenRequest(base, form)
        }
        guard status == 200, let at = json["access_token"] as? String, let rt = json["refresh_token"] as? String else {
            throw AuthError("Home Assistant refused the sign-in (\(json["error_description"] as? String ?? json["error"] as? String ?? String(status)))")
        }
        if session != nil { await signOut() } // signing in again: the earlier session goes
        store(Session(refresh: rt, clientID: client, ha: base, revoke: true))
        setAccess(at, json["expires_in"])
        if haURL == nil { UserDefaults.standard.set(base, forKey: Self.haKey) }
    }

    #if DEBUG
    /// The self-test can stand in for the sign-in sheet (it opens the URL itself and returns the callback).
    var authorizeOverride: ((URL) async throws -> URL)?
    #endif

    private func authorize(_ url: URL) async throws -> URL {
        #if DEBUG
        if let o = authorizeOverride { return try await o(url) }
        #endif
        return try await withCheckedThrowingContinuation { cont in
            let done: (URL?, Error?) -> Void = { [weak self] u, e in
                self?.authSession = nil
                if let u { return cont.resume(returning: u) }
                if (e as? ASWebAuthenticationSessionError)?.code == .canceledLogin { return cont.resume(throwing: AuthError("Sign-in was cancelled")) }
                cont.resume(throwing: e ?? AuthError("Sign-in failed"))
            }
            let s: ASWebAuthenticationSession
            if #available(iOS 17.4, *) {
                s = ASWebAuthenticationSession(url: url, callback: .customScheme("feedme"), completionHandler: done)
            } else {
                s = ASWebAuthenticationSession(url: url, callbackURLScheme: "feedme", completionHandler: done)
            }
            s.presentationContextProvider = self
            s.prefersEphemeralWebBrowserSession = true // nothing to remember, and no "wants to use … to sign in" prompt
            authSession = s
            if !s.start() { authSession = nil; cont.resume(throwing: AuthError("Couldn't open the sign-in page")) }
        }
    }

    nonisolated func presentationAnchor(for session: ASWebAuthenticationSession) -> ASPresentationAnchor {
        MainActor.assumeIsolated {
            UIApplication.shared.connectedScenes.compactMap { ($0 as? UIWindowScene)?.keyWindow }.first ?? ASPresentationAnchor()
        }
    }

    /// The web app's own earlier sign-in (localStorage `feedme.ha`, copied over by the migration): its refresh token
    /// keeps working, as long as refreshes name the client_id it was issued to.
    func adopt(_ a: [String: Any]) throws -> Bool {
        guard session == nil else { return false }
        guard let rt = a["refresh_token"] as? String, !rt.isEmpty, let client = a["clientId"] as? String,
              let clientURL = URL(string: client), clientURL.scheme?.hasPrefix("http") == true else { throw AuthError("Nothing to adopt") }
        let ha = try Self.normalize(a["ha"] as? String ?? client)
        if let h = haURL, h != ha { throw AuthError("That sign-in is for another Home Assistant") }
        store(Session(refresh: rt, clientID: client, ha: ha, revoke: a["revoke"] as? Bool ?? true))
        if let at = a["access_token"] as? String, let ms = (a["expires"] as? NSNumber)?.doubleValue, ms / 1000 > Date().timeIntervalSince1970 + 120 {
            access = (at, Date(timeIntervalSince1970: ms / 1000))
            scheduleRefresh()
        }
        if haURL == nil { UserDefaults.standard.set(ha, forKey: Self.haKey) }
        return true
    }

    // MARK: tokens

    /// A current access token: the one in hand unless it's within a minute of expiring (or `force`).
    func token(force: Bool = false) async throws -> String {
        guard let s = session else { throw AuthError("Not signed in", auth: true) }
        if !force, let a = access, a.expires.timeIntervalSinceNow > 60 { return a.token }
        if let r = refreshing { return try await r.value }
        let t = Task { () throws -> String in
            defer { refreshing = nil }
            let (status, json) = try await tokenRequest(s.ha, ["grant_type": "refresh_token", "refresh_token": s.refresh, "client_id": s.clientID])
            if status == 400 || status == 403 {
                // revoked, or a user who may no longer sign in: this session is over
                if session?.refresh == s.refresh { clear() }
                throw AuthError("Your Home Assistant sign-in expired", auth: true)
            }
            guard status == 200, let at = json["access_token"] as? String else { throw AuthError("Home Assistant answered \(status)") }
            if session?.refresh == s.refresh { setAccess(at, json["expires_in"]) }
            return at
        }
        refreshing = t
        return try await t.value
    }

    private func setAccess(_ token: String, _ expiresIn: Any?) {
        access = (token, Date().addingTimeInterval((expiresIn as? NSNumber)?.doubleValue ?? 1800))
        scheduleRefresh()
    }

    /// Refresh two minutes before expiry while the app runs (a suspended app refreshes on the next request instead).
    private func scheduleRefresh() {
        timer?.cancel()
        guard let a = access else { return }
        let wait = max(5, a.expires.timeIntervalSinceNow - 120)
        timer = Task { [weak self] in
            try? await Task.sleep(for: .seconds(wait))
            guard !Task.isCancelled else { return }
            _ = try? await self?.token(force: true)
        }
    }

    private func tokenRequest(_ ha: String, _ form: [String: String]) async throws -> (Int, [String: Any]) {
        var req = URLRequest(url: URL(string: ha + "/auth/token")!, timeoutInterval: 15)
        req.httpMethod = "POST"
        req.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
        req.httpBody = Self.formBody(form)
        let (data, r) = try await Self.http.data(for: req)
        return ((r as? HTTPURLResponse)?.statusCode ?? 0, (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] ?? [:])
    }

    func signOut() async {
        guard let s = session else { return }
        clear()
        await Self.revoke(s)
    }

    private static func revoke(_ s: Session) async {
        guard s.revoke else { return }
        var req = URLRequest(url: URL(string: s.ha + "/auth/revoke")!, timeoutInterval: 10)
        req.httpMethod = "POST"
        req.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
        req.httpBody = Self.formBody(["token": s.refresh])
        _ = try? await Self.http.data(for: req)
    }

    private func clear() {
        session = nil; access = nil; timer?.cancel(); refreshing = nil
        SecItemDelete(Self.keychainQuery as CFDictionary)
    }

    // MARK: REST (CORS keeps the page itself from calling HA once it's no longer HA's own page)

    func api(path: String, method: String, body: Any?) async throws -> [String: Any] {
        guard path.hasPrefix("/api/"), let s = session, let url = URL(string: s.ha + path) else { throw AuthError("Bad request") }
        for attempt in 0..<2 {
            var req = URLRequest(url: url, timeoutInterval: 20)
            req.httpMethod = method.uppercased()
            req.setValue("Bearer \(try await token(force: attempt > 0))", forHTTPHeaderField: "Authorization")
            if let body, !(body is NSNull) {
                req.setValue("application/json", forHTTPHeaderField: "Content-Type")
                req.httpBody = try JSONSerialization.data(withJSONObject: body, options: [.fragmentsAllowed])
            }
            let (data, r) = try await Self.http.data(for: req)
            let status = (r as? HTTPURLResponse)?.statusCode ?? 0
            if status == 401 && attempt == 0 { continue }
            return ["status": status, "json": (try? JSONSerialization.jsonObject(with: data, options: [.fragmentsAllowed])) ?? NSNull()]
        }
        throw AuthError("Your Home Assistant sign-in expired", auth: true)
    }

    // MARK: Keychain

    private static var keychainQuery: [String: Any] {
        [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: keychainService, kSecAttrAccount as String: "session"]
    }

    private static func loadSession() -> Session? {
        var q = keychainQuery
        q[kSecReturnData as String] = true
        q[kSecMatchLimit as String] = kSecMatchLimitOne
        var out: CFTypeRef?
        guard SecItemCopyMatching(q as CFDictionary, &out) == errSecSuccess, let d = out as? Data else { return nil }
        return try? JSONDecoder().decode(Session.self, from: d)
    }

    private func store(_ s: Session) {
        session = s; access = nil
        let d = try! JSONEncoder().encode(s)
        SecItemDelete(Self.keychainQuery as CFDictionary)
        var q = Self.keychainQuery
        q[kSecValueData as String] = d
        q[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly // refreshes work in the background
        let st = SecItemAdd(q as CFDictionary, nil)
        if st != errSecSuccess { NSLog("FeedMe keychain save failed: %d", st) }
    }

    #if DEBUG
    func resetForTest() {
        clear()
        UserDefaults.standard.removeObject(forKey: Self.haKey)
    }
    #endif

    // MARK: helpers

    private static let http: URLSession = {
        let c = URLSessionConfiguration.ephemeral
        c.requestCachePolicy = .reloadIgnoringLocalCacheData
        c.httpShouldSetCookies = false
        return URLSession(configuration: c)
    }()

    private static func formBody(_ f: [String: String]) -> Data {
        var allowed = CharacterSet.alphanumerics
        allowed.insert(charactersIn: "-._~")
        return f.map { "\($0.key)=\($0.value.addingPercentEncoding(withAllowedCharacters: allowed) ?? "")" }.joined(separator: "&").data(using: .utf8)!
    }

    private static func randomString(_ n: Int) -> String {
        var b = [UInt8](repeating: 0, count: n)
        _ = SecRandomCopyBytes(kSecRandomDefault, n, &b)
        return String(Data(b).base64URL.prefix(n))
    }
}

private extension Data {
    var base64URL: String {
        base64EncodedString().replacingOccurrences(of: "+", with: "-").replacingOccurrences(of: "/", with: "_").replacingOccurrences(of: "=", with: "")
    }
}

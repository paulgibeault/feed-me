import AuthenticationServices
import CryptoKit
import UIKit
import WebKit

/// Home Assistant, optional: where it is (`haURL`, null until the person connects it), signing in with a native
/// web-auth sheet, and the session's tokens. The refresh token lives in the Keychain; the short-lived access token
/// only in memory, refreshed here before it expires. The page asks for a current access token (`auth.token`) for its
/// sync WebSocket (strictly subscriptions and stars; the app never writes entities or calls services in Home Assistant).
///
/// Sign-in uses HA's IndieAuth rules (homeassistant/components/auth/indieauth.py): a redirect to `feedme://` is only
/// accepted if the client_id page, fetched by HA's server (first 10 kB, TLS verified), declares
/// `<link rel="redirect_uri" href="feedme://auth-callback">`. The public page below works for any HA with internet
/// access; HA's own copy of Feed Me (`<ha>/local/feed-me/`) also declares it, for an HA without internet, but only
/// where HA can fetch its own address (plain http, or a certificate HA itself trusts).
///
/// Which one this HA accepts can't be asked up front: HA checks the redirect only once the person's credentials are
/// accepted (`LoginFlowBaseView._async_flow_result_to_response`, the flow's CREATE_ENTRY step); `POST /auth/login_flow`
/// checks only the client_id's form and answers every candidate with the same login form. So the app tries one, and if
/// the sheet is cancelled (HA showed "Invalid redirect URI", or the person gave up) it offers the other. The one that
/// signs in is remembered for that HA and tried first next time.
@MainActor
final class HAAuth: NSObject, ASWebAuthenticationPresentationContextProviding, BridgeHandler {
    static let shared = HAAuth()

    static let redirectURI = "feedme://auth-callback"
    static let publicClientID = "https://paulgibeault.github.io/feed-me/"
    private static let haKey = "haURL"
    private static let clientIDKey = "haClientID" // override (development; e.g. -haClientID http://mac.local:8080/index.html)
    private static let workedKey = "haClientIDWorked" // [HA address: the client_id it last accepted]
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
        var cancelled = false // the sign-in sheet closed without signing in
        init(_ m: String, auth: Bool = false) { errorDescription = m; self.auth = auth }
        static var cancelledSheet: AuthError { var e = AuthError("Sign-in was cancelled"); e.cancelled = true; return e }
    }

    // MARK: bridge

    /// The page's host, for a reload with the new address in the bridge (Bridge.swift sets it).
    weak var host: BridgeHost?

    /// Answers the page's `ha.*` and `auth.*` calls; false for anything else.
    func handle(_ method: String, _ args: BridgeArgs, _ reply: @escaping BridgeReply) -> Bool {
        guard method.hasPrefix("auth.") || method.hasPrefix("ha.") else { return false }
        Task {
            do {
                switch method {
                case "auth.state": reply(state(), nil)
                case "auth.signIn":
                    try await signIn()
                    reply(try await tokenReply(force: false), nil)
                case "auth.token": reply(try await tokenReply(force: args["force"] as? Bool ?? false), nil)
                case "auth.signOut": await signOut(); reply(true, nil)
                case "auth.adopt":
                    let before = haURL
                    let adopted = try adopt(args.raw)
                    reply(["adopted": adopted, "reload": haURL != before], nil)
                    if haURL != before { reloadPage() }
                case "ha.set":
                    let before = haURL
                    let url = try await setHA(args["url"] as? String)
                    reply(url ?? NSNull(), nil)
                    if url != before { reloadPage() }
                case "ha.createHomeFeed": reply(try await createHomeFeed(), nil)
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
    private func reloadPage() {
        host?.reloadWithFreshBridge()
    }

    // MARK: where HA is

    /// "homeassistant.local" → "https://homeassistant.local"; keeps scheme, host and port only.
    /// HTTPS only (G12, #59): plain http would carry the sign-in and its tokens across the network unencrypted. Plain
    /// http to this device itself (loopback) is allowed in Debug builds only, for the development mocks.
    static func normalize(_ raw: String) throws -> String {
        var s = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if !s.contains("://") { s = "https://" + s }
        let hostAllowed = CharacterSet(charactersIn: "abcdefghijklmnopqrstuvwxyz0123456789.-:")
        guard let c = URLComponents(string: s), let scheme = c.scheme?.lowercased(), scheme == "https" || scheme == "http",
              let host = c.host?.lowercased(), !host.isEmpty,
              host.unicodeScalars.allSatisfy({ hostAllowed.contains($0) }) else { throw AuthError("That isn't a web address") }
        if scheme == "http" && !httpAllowed(host) { throw AuthError(httpsOnly) }
        let out = "\(scheme)://\(host.contains(":") ? "[\(host)]" : host)" + (c.port.map { ":\($0)" } ?? "")
        guard URL(string: out + "/auth/providers") != nil else { throw AuthError("That isn't a web address") }
        return out
    }

    static let httpsOnly = "Home Assistant needs an https:// address: plain http would send your sign-in across the network unencrypted."

    /// Plain http: only to this device itself, and only in a Debug build (the mocks in ios/scripts and scripts/).
    static func httpAllowed(_ host: String) -> Bool {
        #if DEBUG
        return host == "localhost" || host == "::1" || host.range(of: #"^127(\.\d{1,3}){3}$"#, options: .regularExpression) != nil
        #else
        return false
        #endif
    }

    /// Connects (checks that a Home Assistant answers there) or, with no address, disconnects. A different HA signs out.
    func setHA(_ raw: String?) async throws -> String? {
        guard let raw, !raw.trimmingCharacters(in: .whitespaces).isEmpty else {
            await signOut()
            UserDefaults.standard.removeObject(forKey: Self.haKey)
            return nil
        }
        let url = try Self.normalize(raw)
        guard let providersURL = URL(string: url + "/auth/providers") else { throw AuthError("That isn't a web address") }
        var req = URLRequest(url: providersURL, timeoutInterval: 10)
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

    private static var publicCandidate: String {
        #if DEBUG
        if let p = UserDefaults.standard.string(forKey: "haPublicClientID"), !p.isEmpty { return p } // self-test stand-in
        #endif
        return publicClientID
    }

    /// The client_ids to try, in order: an override alone; else the one this HA accepted last, then those whose page
    /// (as this phone sees it) declares our redirect, then the rest (HA fetches the page itself, and may reach it when
    /// we can't), public before HA-local.
    private func clientIDs(for ha: String) async -> [String] {
        if let o = UserDefaults.standard.string(forKey: Self.clientIDKey), !o.isEmpty { return [o] }
        var declared: [String] = [], rest: [String] = []
        for c in [Self.publicCandidate, Self.localClientID(ha)] {
            if await Self.declaresRedirect(c) { declared.append(c) } else { rest.append(c) }
        }
        var order = declared + rest
        if let w = Self.worked[ha], let i = order.firstIndex(of: w) { order.insert(order.remove(at: i), at: 0) }
        return order
    }

    /// HA's own copy of Feed Me, as a client_id (see the top of this file).
    static func localClientID(_ ha: String) -> String { ha + "/local/feed-me/" }

    private static var worked: [String: String] {
        get { UserDefaults.standard.dictionary(forKey: workedKey) as? [String: String] ?? [:] }
        set { UserDefaults.standard.set(newValue, forKey: workedKey) }
    }

    private static func declaresRedirect(_ page: String) async -> Bool {
        guard let u = URL(string: page) else { return false }
        guard let (data, r) = try? await http.data(for: URLRequest(url: u, timeoutInterval: 6)),
              (r as? HTTPURLResponse)?.statusCode == 200 else { return false }
        // HA reads only the first 10 kB
        let head = String(decoding: data.prefix(10240), as: UTF8.self)
        return head.contains("rel=\"redirect_uri\"") && head.contains(redirectURI)
    }

    /// Signs in to the Home Assistant connected in Settings (`haURL`); the page checks there is one first (#50).
    func signIn() async throws {
        guard let base = haURL else { throw AuthError("Connect Home Assistant first") }
        let clients = await clientIDs(for: base)
        for (i, client) in clients.enumerated() {
            do {
                try await signIn(base, as: client)
                Self.worked[base] = client
                return
            } catch let e as AuthError where e.cancelled && i + 1 < clients.count {
                // HA may have refused this client_id's redirect (it shows "Invalid redirect URI" after the password)
                guard await offerOtherMethod(base, next: clients[i + 1]) else { throw e }
            }
        }
    }

    #if DEBUG
    private(set) var offeredOther = 0 // self-test: how many times "Try the other sign-in method" was offered
    #endif

    /// After a cancelled sheet: "Try the other sign-in method", or not.
    private func offerOtherMethod(_ ha: String, next: String) async -> Bool {
        #if DEBUG
        offeredOther += 1
        #endif
        let local = next.hasPrefix(ha + "/")
        let alert = UIAlertController(
            title: "Sign in another way?",
            message: "If Home Assistant said \"Invalid redirect URI\" after your password, it couldn't open the page that "
                + "lets Feed Me sign in" + (local ? " (it may have no internet access). Feed Me can use the copy on your Home Assistant instead."
                                                  : ". Feed Me can use the Feed Me website's page instead."),
            preferredStyle: .alert)
        var top: UIViewController?
        for _ in 0..<30 { // the sign-in sheet may still be closing
            top = Self.keyWindow?.rootViewController
            while let p = top?.presentedViewController { top = p }
            if top?.isBeingDismissed != true { break }
            try? await Task.sleep(for: .milliseconds(100))
        }
        guard let top, top.isBeingDismissed != true else { return false }
        return await withCheckedContinuation { (c: CheckedContinuation<Bool, Never>) in
            var answered = false
            let answer = { (yes: Bool) in if !answered { answered = true; c.resume(returning: yes) } }
            alert.addAction(UIAlertAction(title: "Not now", style: .cancel) { _ in answer(false) })
            alert.addAction(UIAlertAction(title: "Try the other sign-in method", style: .default) { _ in answer(true) })
            alert.preferredAction = alert.actions.last
            top.present(alert, animated: true)
            #if DEBUG
            if UserDefaults.standard.bool(forKey: "FeedMeAuthTryOther") { // self-test: press it, as the person would
                DispatchQueue.main.asyncAfter(deadline: .now() + 1) { alert.dismiss(animated: true) { answer(true) } }
            }
            #endif
        }
    }

    private func signIn(_ base: String, as client: String) async throws {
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
        // HA's own copy of the page (the HA-local client_id) may be an old one whose sign-in didn't pass the challenge
        // on: HA then refuses a verifier it has nothing to check against. Only for that client is the code exchanged
        // again without one, and it's logged; for any other client_id that answer is a refused sign-in.
        if status == 400, (json["error_description"] as? String)?.contains("no code challenge") == true {
            guard client == Self.localClientID(base) else {
                NSLog("FeedMe sign-in: Home Assistant had no code challenge for %@; not retrying without PKCE", client)
                throw AuthError("Home Assistant refused the sign-in (it had no code challenge for this sign-in)")
            }
            NSLog("FeedMe sign-in: Home Assistant had no code challenge for its own copy of Feed Me; exchanging the code without PKCE")
            form["code_verifier"] = nil
            (status, json) = try await tokenRequest(base, form)
        }
        guard status == 200, let at = json["access_token"] as? String, let rt = json["refresh_token"] as? String else {
            throw AuthError("Home Assistant refused the sign-in (\(json["error_description"] as? String ?? json["error"] as? String ?? String(status)))")
        }
        if session != nil { await signOut() } // signing in again: the earlier session goes
        store(Session(refresh: rt, clientID: client, ha: base, revoke: true))
        setAccess(at, json["expires_in"])
    }

    #if DEBUG
    /// The self-test can stand in for the sign-in sheet (it opens the URL itself and returns the callback).
    var authorizeOverride: ((URL) async throws -> URL)?
    #endif

    private func authorize(_ url: URL) async throws -> URL {
        #if DEBUG
        if let o = authorizeOverride { return try await o(url) }
        let seenBefore = await Self.mockAuthorizeCount()
        #endif
        return try await withCheckedThrowingContinuation { cont in
            var finished = false
            let done: (URL?, Error?) -> Void = { [weak self] u, e in
                guard !finished else { return }
                finished = true
                self?.authSession = nil
                if let u { return cont.resume(returning: u) }
                if (e as? ASWebAuthenticationSessionError)?.code == .canceledLogin { return cont.resume(throwing: AuthError.cancelledSheet) }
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
            if !s.start() { finished = true; authSession = nil; return cont.resume(throwing: AuthError("Couldn't open the sign-in page")) }
            #if DEBUG
            // self-test (-FeedMeAuthCancelAfter <seconds>): a sheet still open then is cancelled, as the person would
            // when HA shows "Invalid redirect URI". Against the mock HA it also waits (up to 60 s more) for the mock to
            // have logged this sheet's authorize request: a sheet slow to load on a busy Mac was cancelled before it
            // got there, so HA never refused the client_id and the client_id check failed.
            let after = UserDefaults.standard.double(forKey: "FeedMeAuthCancelAfter")
            if after > 0 {
                Task { @MainActor [weak self] in
                    try? await Task.sleep(for: .seconds(after))
                    if let before = seenBefore {
                        for _ in 0..<120 {
                            if finished { return }
                            if let n = await Self.mockAuthorizeCount(), n > before { break }
                            try? await Task.sleep(for: .milliseconds(500))
                        }
                        try? await Task.sleep(for: .seconds(1)) // an accepted client_id's redirect is back by then
                    }
                    guard !finished, self?.authSession === s else { return }
                    NSLog("FeedMe self-test: cancelling the sign-in sheet")
                    s.cancel()
                    done(nil, ASWebAuthenticationSessionError(.canceledLogin)) // in case cancel() doesn't call back
                }
            }
            #endif
        }
    }

    #if DEBUG
    /// Self-test: how many authorize requests (accepted or refused) the mock HA (-FeedMeAuthTest) has logged; nil
    /// when the sheet isn't cancelled by the self-test, or the mock can't be reached.
    private static func mockAuthorizeCount() async -> Int? {
        guard UserDefaults.standard.double(forKey: "FeedMeAuthCancelAfter") > 0,
              let mock = UserDefaults.standard.string(forKey: "FeedMeAuthTest"), let u = URL(string: mock + "/mock/state"),
              let (d, _) = try? await http.data(for: URLRequest(url: u, timeoutInterval: 3)),
              let log = (try? JSONSerialization.jsonObject(with: d) as? [String: Any])?["log"] as? [String] else { return nil }
        return log.filter { $0.hasPrefix("authorize ") }.count
    }
    #endif

    nonisolated func presentationAnchor(for session: ASWebAuthenticationSession) -> ASPresentationAnchor {
        MainActor.assumeIsolated {
            Self.keyWindow ?? ASPresentationAnchor()
        }
    }

    private static var keyWindow: UIWindow? {
        UIApplication.shared.connectedScenes.compactMap { ($0 as? UIWindowScene)?.keyWindow }.first
    }

    /// The web app's own earlier sign-in (localStorage `feedme.ha`, left from when the page was served by Home Assistant): its refresh token
    /// keeps working, as long as refreshes name the client_id it was issued to.
    func adopt(_ a: [String: Any]) throws -> Bool {
        guard session == nil else { return false }
        guard let rt = a["refresh_token"] as? String, !rt.isEmpty, let client = a["clientId"] as? String,
              let clientURL = URL(string: client), clientURL.isWebURL else { throw AuthError("Nothing to adopt") }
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
                // Only Home Assistant's own word ends the session: the refresh token is unknown or revoked
                // (invalid_grant), or the user may no longer sign in (access_denied). A 400 or 403 without it (HA's
                // IP ban, a proxy, a hiccup) is tried again later, still signed in (G9, #59).
                let err = json["error"] as? String
                guard err == "invalid_grant" || err == "access_denied" else {
                    throw AuthError("Home Assistant refused to renew the sign-in (\(status)); trying again later")
                }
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

    // MARK: the Home feed's list (#67)

    /// Makes the household's Home Feed list: HA's Local To-do config flow, with the list named "Home Feed" (so its
    /// entity is todo.home_feed). The first admin to open Feed Me does it. Only this flow, with this name: the page
    /// passes nothing in, so it can't start any other config flow. HA itself refuses anyone who isn't an admin.
    /// That flow is only on HA's REST API (the page has only the WebSocket), hence a call of its own here.
    func createHomeFeed() async throws -> Bool {
        guard let s = session else { throw AuthError("Not signed in", auth: true) }
        let t = try await token()
        func post(_ path: String, _ body: [String: Any]) async throws -> [String: Any] {
            var req = URLRequest(url: URL(string: s.ha + path)!, timeoutInterval: 15)
            req.httpMethod = "POST"
            req.setValue("Bearer \(t)", forHTTPHeaderField: "Authorization")
            req.setValue("application/json", forHTTPHeaderField: "Content-Type")
            req.httpBody = try JSONSerialization.data(withJSONObject: body)
            let (data, r) = try await Self.http.data(for: req)
            let status = (r as? HTTPURLResponse)?.statusCode ?? 0
            guard status == 200 else {
                throw AuthError(status == 401 || status == 403 ? "Only a Home Assistant admin can set up Home" : "Home Assistant answered \(status)")
            }
            return (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] ?? [:]
        }
        let flow = try await post("/api/config/config_entries/flow", ["handler": "local_todo"])
        guard let id = flow["flow_id"] as? String, !id.isEmpty, id.unicodeScalars.allSatisfy({ CharacterSet.alphanumerics.contains($0) && $0.isASCII })
        else { throw AuthError("Home Assistant didn't start the to-do list set-up") }
        let done = try await post("/api/config/config_entries/flow/\(id)", ["todo_list_name": "Home Feed"])
        return done["type"] as? String == "create_entry"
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
        UserDefaults.standard.removeObject(forKey: Self.workedKey)
    }
    #endif

    // MARK: helpers

    private static let http: URLSession = {
        let c = URLSessionConfiguration.ephemeral
        c.requestCachePolicy = .reloadIgnoringLocalCacheData
        c.httpShouldSetCookies = false
        c.httpCookieAcceptPolicy = .never
        c.urlCache = nil
        OfflineGuard.apply(c) // the self-tests' no-internet mode (Debug)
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

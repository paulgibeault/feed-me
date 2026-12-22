#if DEBUG
import UIKit
import WebKit

/// Development-only check of Home Assistant in the app, against `scripts/mock_ha.py`: run with
/// `-FeedMeAuthTest <mock HA URL>` (see ios/scripts/authtest-sim.sh). Starts with no HA, adopts the web app's old
/// sign-in, syncs (verifying sync-only: no Home feed, no Play on TV, no REST/service calls), signs out, signs in with
/// the real sign-in sheet (or, with `-FeedMeAuthBypass YES`, by following the redirect itself), turns sync off and disconnects.
/// With `-FeedMeAuthClientTest YES` it instead checks the choice of client_id against a mock HA that can't fetch the
/// public page (`/mock/config?offline=1`): the first sheet is cancelled, the other method is offered and signs in,
/// and the next sign-in goes straight to the one that worked.
/// Logs `SELFTEST-AUTH <step> <json>` lines.
@MainActor
enum AuthSelfTest {
    static var mock: String? { UserDefaults.standard.string(forKey: "FeedMeAuthTest") }
    private enum Step { case start, adopting, disconnecting, finished }
    private static var step = Step.start

    static func pageLoaded(_ web: WKWebView) {
        guard let mock else { return }
        if UserDefaults.standard.bool(forKey: "FeedMeAuthBypass") {
            HAAuth.shared.authorizeOverride = { url in try await followRedirect(url) }
        }
        if UserDefaults.standard.bool(forKey: "FeedMeAuthClientTest") { return clientChoice(mock) }
        Task {
            try? await Task.sleep(for: .seconds(2.5))
            switch step {
            case .start:
                step = .adopting
                let r = await run(web, """
                const out = { ha: window.native.ha, caps: window.native.caps.includes('auth'), hosted: haHosted(), homeOn: homeOn(), auth: !!AC.auth, feeds: S.feeds.length };
                renderAccount(); out.connectShown = !!$('#s-account [data-acct="connect"]');
                out.account = $('#s-account').innerText.replace(/\\s+/g, ' ').trim().slice(0, 160);
                S.articles.set('st-v', { id: 'st-v', feedId: S.feeds[0]?.id, title: 'A video', link: 'https://www.youtube.com/watch?v=x', video: 'x', date: Date.now(), html: '', text: '', read: false, starred: false, added: Date.now() });
                selectArticle('st-v'); await new Promise(r => setTimeout(r, 300)); out.tvShown = !!$('[data-act="tv"]'); S.articles.delete('st-v');
                try { await window.native.call('ha.set', { url: 'http://127.0.0.1:9' }); out.badAddress = 'accepted?'; } catch (e) { out.badAddress = e.message; }
                // Sign in with no Home Assistant connected: the page says so itself (#50), and nothing reaches the app
                await haNativeSignIn(); out.signInNoHA = $('#toast').textContent; out.signInNoHAState = (await window.native.call('auth.state')).signedIn;
                // what the web app (served by Home Assistant) kept: its own sign-in, issued to client_id <HA>/
                localStorage.setItem('feedme.ha', JSON.stringify({ access_token: 'stale', refresh_token: 'legacy-rt', expires: 0, clientId: \(json(mock + "/")), from: 'feedme' }));
                return JSON.stringify(out);
                """)
                NSLog("SELFTEST-AUTH no-ha %@", r)
                web.reload() // first run with the old sign-in: the page hands it to the app, which reloads with native.ha
            case .adopting:
                // the hand-over load has no native.ha yet; and only one of the loads' checks may go on
                guard await run(web, "return String(!!window.native.ha)") == "true", step == .adopting else { return }
                step = .disconnecting
                let r1 = await run(web, """
                const out = {};
                for (let i = 0; i < 80 && !(AC.last || AC.err); i++) await new Promise(r => setTimeout(r, 250));
                out.ha = window.native.ha; out.auth = !!AC.auth; out.user = AC.user?.name; out.err = AC.err;
                out.oldTokenLeft = localStorage.getItem('feedme.ha'); out.feeds = S.feeds.map(f => f.title);
                out.state = await window.native.call('auth.state');
                out.homeOn = homeOn();
                // Home (#67): the owner is an admin, so the app makes the list (ha.createHomeFeed, REST) and reads it
                for (let i = 0; i < 60 && !HOME.lastFetched; i++) await new Promise(r => setTimeout(r, 250));
                out.home = { fetched: !!HOME.lastFetched, err: HOME.error || '', row: !!$('#nav [data-id="home"]') };
                S.articles.set('st-v2', { id: 'st-v2', feedId: S.feeds[0]?.id, title: 'A video', link: 'https://www.youtube.com/watch?v=x', video: 'x', date: Date.now(), html: '', text: '', read: false, starred: false, added: Date.now() });
                selectArticle('st-v2'); await new Promise(r => setTimeout(r, 200)); out.tvShown = !!$('[data-act="tv"]'); S.articles.delete('st-v2');
                try { await window.native.call('ha.api', { path: '/api/' }); out.haApi = 'still?'; } catch (e) { out.haApi = e.message; }
                const a = { id: 'st-star', feedId: 'mockfeed', title: 'Starred in the test', link: 'http://example.com/s', date: Date.now(), html: '<p>x</p>', text: 'x', read: false, starred: true, added: Date.now() };
                S.articles.set(a.id, a); starChanged(a); clearTimeout(syncTimer); syncTimer = null;
                await sync(); while (AC.busy) await AC.busy;
                const t1 = (await window.native.call('auth.token')).access_token, t2 = (await window.native.call('auth.token', { force: true })).access_token;
                out.forcedRefresh = t1 !== t2;
                // with a short token life (EXPIRES_IN=122: refreshed 5 s after issue) the app's timer has replaced it by now
                await new Promise(r => setTimeout(r, 7000));
                out.tokenAfter7s = (await window.native.call('auth.token')).access_token === t2 ? 'same' : 'refreshed';
                return JSON.stringify(out);
                """)
                NSLog("SELFTEST-AUTH adopted %@", r1)
                NSLog("SELFTEST-AUTH mock-after-adopt %@", await mockState())
                NSLog("SELFTEST-AUTH g9-g12 %@", await refusedRefreshAndHTTP())
                let r2 = await run(web, """
                window.confirm = () => true;
                window.askConfirm = async () => true;
                await accountAction('signout'); await new Promise(r => setTimeout(r, 1000));
                const out = { authAfterSignOut: !!AC.auth, state: await window.native.call('auth.state') };
                try { await window.native.call('auth.token'); out.token = 'still?'; } catch (e) { out.token = e.message; }
                haLogin();
                for (let i = 0; i < 120 && !(AC.auth && (AC.last || AC.err)); i++) await new Promise(r => setTimeout(r, 250));
                out.signedIn = !!AC.auth; out.user = AC.user?.name; out.err = AC.err; out.state2 = await window.native.call('auth.state');
                renderAccount(); out.account = $('#s-account').innerText.replace(/\\s+/g, ' ').trim().slice(0, 200);
                return JSON.stringify(out);
                """)
                NSLog("SELFTEST-AUTH signout-signin %@", r2)
                let before = await mockState()
                let r3 = await run(web, """
                const box = $('#s-ha-nosync'); box.checked = true; await accountAction('nosync');
                const a = S.articles.get('st-star'); a.starred = false; starChanged(a); await sync();
                await new Promise(r => setTimeout(r, 2500));
                return JSON.stringify({ noSync: noSync(), account: $('#s-account').innerText.replace(/\\s+/g, ' ').trim().slice(0, 120) });
                """)
                let after = await mockState()
                func writes(_ s: String) -> Int { s.components(separatedBy: "ws frontend/set_user_data").count - 1 }
                NSLog("SELFTEST-AUTH no-sync %@ writesBefore=%d writesAfter=%d", r3, writes(before), writes(after))
                _ = await run(web, """
                $('#s-ha-nosync').checked = false; await accountAction('nosync'); while (AC.busy) await AC.busy;
                await new Promise(r => setTimeout(r, 500)); accountAction('disconnect'); return 'ok';
                """)
            case .disconnecting:
                guard await run(web, "return String(!window.native.ha)") == "true", step == .disconnecting else { return } // not a late check of an earlier load
                step = .finished
                let r = await run(web, """
                return JSON.stringify({ ha: window.native.ha, hosted: haHosted(), homeOn: homeOn(), auth: !!AC.auth, state: await window.native.call('auth.state'),
                  connectShown: (renderAccount(), !!$('#s-account [data-acct="connect"]')) });
                """)
                NSLog("SELFTEST-AUTH disconnected %@", r)
                NSLog("SELFTEST-AUTH mock-final %@", await mockState())
                _ = await run(web, "$('#btn-settings').click(); return 'ok'") // for the screenshot
                NSLog("SELFTEST-AUTH done")
            case .finished: break
            }
        }
    }

    /// G9: a refresh refused with a 403 that isn't HA's invalid_grant (an IP ban, a proxy) is an error, not the end of
    /// the session; refreshing works again once HA does. G12: normalize takes https only, and loopback http (Debug).
    private static func refusedRefreshAndHTTP() async -> String {
        guard let mock else { return "{}" }
        let auth = HAAuth.shared
        var out: [String: Any] = [:]
        _ = try? await URLSession.shared.data(from: URL(string: mock + "/mock/refresh?fail=403")!)
        do { _ = try await auth.token(force: true); out["refused"] = "issued?" }
        catch let e as HAAuth.AuthError { out["refused"] = e.errorDescription ?? ""; out["refusedAuth"] = e.auth }
        catch { out["refused"] = error.localizedDescription }
        out["signedInAfter403"] = auth.state()["signedIn"]
        _ = try? await URLSession.shared.data(from: URL(string: mock + "/mock/refresh?fail=")!)
        do { _ = try await auth.token(force: true); out["after"] = "ok" } catch { out["after"] = error.localizedDescription }
        for (k, raw) in ["lan": "http://192.168.1.20:8123", "loopback": "http://127.0.0.1:8123", "bare": "homeassistant.local:8123", "https": "HTTPS://Ha.Example"] {
            do { out[k] = try HAAuth.normalize(raw) } catch { out[k] = "refused: " + error.localizedDescription }
        }
        let d = (try? JSONSerialization.data(withJSONObject: out)) ?? Data("{}".utf8)
        return String(decoding: d, as: UTF8.self)
    }

    private static var clientStarted = false
    private static func clientChoice(_ mock: String) {
        guard !clientStarted else { return }
        clientStarted = true
        Task {
            try? await Task.sleep(for: .seconds(2.5))
            let auth = HAAuth.shared
            var out: [String: Any] = [:]
            @MainActor func attempt(_ n: String) async {
                do { try await auth.signIn(); out[n] = auth.state()["clientId"] } catch { out[n + "Error"] = error.localizedDescription }
                out[n + "Offered"] = auth.offeredOther
            }
            do { out["ha"] = try await auth.setHA(mock) } catch { out["haError"] = error.localizedDescription }
            await attempt("first")
            await auth.signOut()
            await attempt("second") // remembered: straight to the one that worked, nothing more offered
            await auth.signOut()
            let state = await mockState()
            out["mockLog"] = ((try? JSONSerialization.jsonObject(with: Data(state.utf8))) as? [String: Any])?["log"] ?? state
            let d = (try? JSONSerialization.data(withJSONObject: out)) ?? Data("{}".utf8)
            NSLog("SELFTEST-AUTH client-choice %@", String(decoding: d, as: UTF8.self))
            NSLog("SELFTEST-AUTH client-done")
        }
    }

    private static func run(_ web: WKWebView, _ js: String) async -> String {
        do { return try await web.callAsyncJavaScript(js, contentWorld: .page) as? String ?? "null" }
        catch { return "JS error: \(error)" }
    }

    private static func mockState() async -> String {
        guard let mock, let (d, _) = try? await URLSession.shared.data(from: URL(string: mock + "/mock/state")!) else { return "unreachable" }
        return String(decoding: d, as: UTF8.self)
    }

    /// Stand-in for the sign-in sheet: open the authorize URL and return where it redirects (the mock HA redirects at once).
    private static func followRedirect(_ url: URL) async throws -> URL {
        final class Stop: NSObject, URLSessionTaskDelegate {
            func urlSession(_ s: URLSession, task: URLSessionTask, willPerformHTTPRedirection r: HTTPURLResponse, newRequest: URLRequest) async -> URLRequest? { nil }
        }
        let (_, r) = try await URLSession.shared.data(for: URLRequest(url: url), delegate: Stop())
        guard let loc = (r as? HTTPURLResponse)?.value(forHTTPHeaderField: "Location"), let u = URL(string: loc) else {
            throw HAAuth.AuthError.cancelledSheet // HA kept its page open (refused the redirect): the person would cancel
        }
        return u
    }

    private static func json(_ s: String) -> String {
        String(data: try! JSONSerialization.data(withJSONObject: [s]), encoding: .utf8)!.dropFirst().dropLast().description
    }
}
#endif

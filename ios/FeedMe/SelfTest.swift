#if DEBUG
import UIKit
import WebKit

/// Development-only check of the page ↔ native audio path, run with the launch argument
/// `-FeedMeSelfTest <audio URL>` (see ios/scripts/selftest-sim.sh). It plays a made-up episode through the page's
/// own playEpisode, presses play/pause the way AirPods do, reloads the page mid-episode and logs what the page
/// sees at each step as `SELFTEST <step> <json>` lines.
@MainActor
enum SelfTest {
    static var audioURL: String? { UserDefaults.standard.string(forKey: "FeedMeSelfTest") }
    private static var started = false

    static func pageLoaded(_ web: WKWebView) {
        guard let audio = audioURL else { return }
        if started {
            // the reload step: the page must come back to the same episode, still playing, at the same place
            Task {
                try? await Task.sleep(for: .seconds(3))
                await log(web, "after-reload") // must still be playing, at the same place, with a Pause button
                // play to the end, then Play again must start over (as <audio> does)
                _ = try? await web.evaluateJavaScript("P.el.currentTime = P.el.duration - 2; true", contentWorld: .page)
                try? await Task.sleep(for: .seconds(4))
                await log(web, "ended")
                _ = try? await web.evaluateJavaScript("togglePlay('selftest'); true", contentWorld: .page)
                try? await Task.sleep(for: .seconds(2))
                await log(web, "play-again")
                AudioEngine.shared.sleep(after: 1) // the native half of the sleep timer
                try? await Task.sleep(for: .seconds(2))
                await log(web, "sleep-timer")
                finish(web)
            }
            return
        }
        started = true
        Task {
            try? await Task.sleep(for: .seconds(2))
            await log(web, "start")
            // the app's own fetch: with no proxies a real feed can only load through it (direct is blocked by CORS)
            let fetchJS = """
            const keep = S.settings.proxies; S.settings.proxies = [];
            const out = {};
            try { const r = await fetchVia('https://feeds.npr.org/1001/rss.xml', null, t => t.length); out.feed = r; } catch (e) { out.feed = e.message; }
            try { const r = await fetchVia('https://www.npr.org/', null, t => /<html/i.test(t), { page: true }); out.page = r; } catch (e) { out.page = e.message; }
            try { await fetchVia('https://www.npr.org/no-such-page-feedme-selftest', null); out.missing = 'loaded?'; } catch (e) { out.missing = e.message; }
            // a full refresh of every subscribed feed, as away from home: no proxy at all
            while (S.refreshing) await new Promise(r => setTimeout(r, 300));
            S.feeds.forEach(f => { delete f.via; delete f.error; });
            await refreshAll(S.feeds, { quiet: true });
            out.feeds = S.feeds.length;
            out.failed = S.feeds.filter(f => f.error).map(f => host(f.url) + ': ' + f.error);
            out.refreshed = S.feeds.filter(f => !f.error).length; out.storedApp = S.feeds.filter(f => f.via === 'app').length;
            S.settings.proxies = keep;
            return JSON.stringify(out);
            """
            let fetched = (try? await web.callAsyncJavaScript(fetchJS, contentWorld: .page)) as? String ?? "null"
            NSLog("SELFTEST fetch %@", fetched)
            // download the episode first: it must then play from the file, and finishing it removes the file
            let dlJS = """
            S.articles.set('selftest', { id: 'selftest', title: 'Self-test episode', audio: \(json(audio)), feedId: null, pos: 0 });
            await window.native.call('download.start', { url: epUrl(\(json(audio))) });
            DL.set(epUrl(\(json(audio))), { state: 'progress', p: 0 });
            for (let i = 0; i < 40 && DL.get(epUrl(\(json(audio))))?.state !== 'done'; i++) await new Promise(r => setTimeout(r, 250));
            // a web page where audio should be is refused, not saved as a "download"
            const page = \(json(audio)).replace(/[^/]*$/, '');
            const errs = []; window.native.on('download', x => { if (x.url === page && x.state === 'error') errs.push(x.error); });
            await window.native.call('download.start', { url: page });
            for (let i = 0; i < 20 && !errs.length; i++) await new Promise(r => setTimeout(r, 250));
            return JSON.stringify({ episode: DL.get(epUrl(\(json(audio)))) || null, htmlPage: errs[0] || 'no error?', htmlListed: (await window.native.call('download.list', { urls: [page] })).length });
            """
            let dl = (try? await web.callAsyncJavaScript(dlJS, contentWorld: .page)) as? String ?? "null"
            NSLog("SELFTEST download %@", dl)
            let js = """
            S.articles.set('selftest', { id: 'selftest', title: 'Self-test episode', audio: \(json(audio)), feedId: null, pos: 0 });
            playEpisode('selftest', { at: 2 });
            true;
            """
            _ = try? await web.evaluateJavaScript(js, contentWorld: .page)
            try? await Task.sleep(for: .seconds(4))
            await log(web, "playing")
            AudioEngine.shared.toggle() // AirPods click: pause
            try? await Task.sleep(for: .seconds(2))
            await log(web, "paused-by-remote")
            AudioEngine.shared.toggle() // AirPods click: resume
            try? await Task.sleep(for: .seconds(3))
            await log(web, "resumed-by-remote")
            _ = try? await web.evaluateJavaScript("skip(30); true", contentWorld: .page)
            try? await Task.sleep(for: .seconds(2))
            await log(web, "skipped-30")
            web.reload()
        }
    }

    private static func finish(_ web: WKWebView) {
        Task {
            _ = try? await web.evaluateJavaScript("document.querySelector('#mini-close').click(); true", contentWorld: .page)
            try? await Task.sleep(for: .seconds(1))
            await log(web, "closed")
            NSLog("SELFTEST done")
        }
    }

    // (the async evaluateJavaScript traps on a script whose value is undefined, so every script ends in a value)
    private static func log(_ web: WKWebView, _ step: String) async {
        let js = """
        JSON.stringify({ native: !!NATIVE, el: P.el && P.el.constructor.name, id: P.id, src: P.el && P.el.src,
          t: P.el && Math.round(P.el.currentTime * 10) / 10, d: P.el && Math.round(P.el.duration), paused: P.el && P.el.paused,
          mini: document.body.classList.contains('has-mini'), miniTitle: document.querySelector('#mini-title')?.textContent,
          miniSub: document.querySelector('#mini-sub')?.textContent, btn: document.querySelector('#mini-play')?.getAttribute('aria-label'),
          dl: (DL.get(epUrl(S.articles.get('selftest')?.audio || '')) || {}).state || null, done: !!S.articles.get('selftest')?.done, pos: S.articles.get('selftest')?.pos, ms: MS })
        """
        let page = (try? await web.evaluateJavaScript(js, contentWorld: .page)) as? String ?? "null"
        let native = AudioEngine.shared.state()
        NSLog("SELFTEST %@ page=%@ native=%@", step, page, String(describing: native))
    }

    private static func json(_ s: String) -> String {
        String(data: try! JSONSerialization.data(withJSONObject: [s]), encoding: .utf8)!.dropFirst().dropLast().description
    }
}
#endif

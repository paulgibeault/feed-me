#if DEBUG
import AVFoundation
import AVKit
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
    /// `-FeedMeNetwork YES` (NETWORK=1 selftest-sim.sh): also run the steps that need the internet.
    private static var network: Bool { UserDefaults.standard.bool(forKey: "FeedMeNetwork") }
    /// The self-test's servers (selftest-sim.sh), from the episode's address (http://127.0.0.1:<media port>/episode.m4a)
    /// and the page's (-FeedMeURL http://localhost:<app port>/index.html):
    ///   base   the media server over plain http (a loopback address: the app leaves it on http)
    ///   tls    the same server as http://feedme.localhost:<port>/: not a local-network name, so the app asks for it over
    ///          https, which that server also answers (range_serve.py --tls)
    ///   plain  the page's server as http://feedme.localhost:<port>/: upgraded the same way, but it has no https (an
    ///          "http-only site")
    private static func hosts(_ audio: String) -> (base: String, tls: String, plain: String) {
        let base = audio.replacingOccurrences(of: "episode.m4a", with: "")
        let named = { (s: String) -> String in
            guard var c = URLComponents(string: s) else { return s }
            c.host = "feedme.localhost"; c.path = "/"; c.query = nil
            return c.string ?? s
        }
        return (base, named(base), named(UserDefaults.standard.string(forKey: "FeedMeURL") ?? "http://localhost:8093/"))
    }
    /// Feeds the https-net step reads through the app (one per line; `-FeedMeCheckFeeds "$(cat list)"` checks others):
    /// by default http:// feeds (the old built-in list, now the household list on Home Assistant), which must all work over https.
    /// Episodes the https-net step loads into the player (one per line, `-FeedMeCheckEpisodes`).
    private static var checkEpisodes: String {
        UserDefaults.standard.string(forKey: "FeedMeCheckEpisodes")
            ?? "http://sphinx.acast.com/p/open/s/6317334a1d831c0012694122/e/6b03e7e05b787c2d4bede0f7/media.mp3"
    }
    private static var checkFeeds: String {
        UserDefaults.standard.string(forKey: "FeedMeCheckFeeds") ?? """
        http://feeds.feedburner.com/GiantRobotsSmashingIntoOtherGiantRobots
        http://feeds.feedburner.com/PSBlog
        http://feeds.ign.com/ign/games-all
        http://feeds.wired.com/wired/index
        http://www.gamespot.com/rss/game_updates.php
        http://www.hackaday.com/rss.xml
        http://www.idahopress.com/search/?f=rss&t=article&c=eyeonboise&l=50&s=start_time&sd=desc
        http://www.idahopress.com/search/?f=rss&t=article&l=50&s=start_time&sd=desc&k%5B%5D=%23topstory
        http://www.npr.org/rss/rss.php?id=1001
        """
    }

    static func pageLoaded(_ web: WKWebView) {
        AuthSelfTest.pageLoaded(web) // Home Assistant sign-in self-test (-FeedMeAuthTest), AuthSelfTest.swift
        NativeSelfTest.pageLoaded(web) // Siri, Shortcuts, links, widgets (-FeedMeNativeTest), NativeSelfTest.swift
        ytCheck(web)
        guard let audio = audioURL else { return }
        if started {
            // the reload step: the page must come back to the same episode, still playing, at the same place.
            // Waits for the page's start-up (init() reads IndexedDB after the load event) and for the app's answer to its
            // restore load, not a set time: on a busy Mac that can take a while.
            Task {
                let settled = "!!(S.ready && P.id && P.el.readyState >= 1 && !P.el.paused)" // never undefined (see log)
                for _ in 0..<40 where (try? await web.evaluateJavaScript(settled, contentWorld: .page)) as? Bool != true {
                    try? await Task.sleep(for: .milliseconds(250))
                }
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
            // With NETWORK=1 (-FeedMeNetwork YES) the steps that need the internet run first, as a new install would:
            // NPR, the starter feeds, httpbin, httpforever and acast (fetch-net, https-net). Without it the app runs in
            // its no-internet mode (OfflineGuard.swift) and the same paths are checked on the local servers (fetch, https).
            if network {
                // the app's own fetch (APP_FETCH): a real feed can only load through it (a direct fetch is blocked by CORS)
                let fetchJS = """
                const out = {};
                try { out.feed = { app: APP_FETCH, result: await fetchText('https://feeds.npr.org/1001/rss.xml', t => t.length) }; } catch (e) { out.feed = e.message; }
                try { out.page = { app: APP_FETCH, result: await fetchText('https://www.npr.org/', t => /<html/i.test(t)) }; } catch (e) { out.page = e.message; }
                try { await fetchText('https://www.npr.org/no-such-page-feedme-selftest'); out.missing = 'loaded?'; } catch (e) { out.missing = e.message; }
                // a full refresh of every subscribed feed, as away from home: no proxy at all (with none, the ticked
                // first-launch topics, as a new install would take them, so the starter feeds are what gets refreshed)
                if (!S.feeds.length) { if (!AC.welcome?.topics) welcomeOpen(TOPICS(), { topics: true }); welcomeDone(); }
                while (S.refreshing) await new Promise(r => setTimeout(r, 300));
                S.feeds.forEach(f => { delete f.error; });
                await refreshAll(S.feeds, { quiet: true });
                out.feeds = S.feeds.length;
                out.failed = S.feeds.filter(f => f.error).map(f => host(f.url) + ': ' + f.error);
                out.refreshed = S.feeds.filter(f => !f.error).length;
                return JSON.stringify(out);
                """
                let fetched = (try? await web.callAsyncJavaScript(fetchJS, contentWorld: .page)) as? String ?? "null"
                NSLog("SELFTEST fetch-net %@", fetched)
                // no http to the internet (ATS): http feeds, redirects, pictures and episodes go over https instead,
                // and a site with no https says so plainly
                let httpsJS = """
                const out = { feeds: {} };
                const feeds = \(json(checkFeeds)).split('\\n').map(x => x.trim()).filter(Boolean);
                await Promise.all(feeds.map(async u => { try { const n = await fetchText(u, t => parseFeed(t, u).items.length); out.feeds[u] = (APP_FETCH ? 'app ' : 'direct ') + n + ' items'; } catch (e) { out.feeds[u] = 'FAILED ' + e.message; } }));
                const r = await window.native.call('fetch', { url: 'http://www.npr.org/rss/rss.php?id=1001' }); out.finalUrl = r.url;
                const say = async (k, url) => { try { const x = await window.native.call('fetch', { url }); out[k] = x.status + ' ' + x.url; } catch (e) { out[k] = String(e.message || e); } };
                await say('httpOnly', 'http://httpforever.com/'); // no https at all: must say so
                await say('redirect', 'https://httpbin.org/redirect-to?url=http%3A%2F%2Fexample.com%2F'); // followed over https
                try { await fetchText('http://httpforever.com/'); out.httpOnlyPage = 'loaded?'; } catch (e) { out.httpOnlyPage = e.message; }
                out.toHttps = [toHttps('http://example.com/a.jpg'), toHttps('http://127.0.0.1:8/x'), toHttps('http://mac.local/x'), toHttps('http://localhost/x')];
                const img = new Image(); document.body.append(img);
                const done = new Promise(res => { img.onload = res; setTimeout(res, 8000); });
                img.src = 'http://httpbin.org/image/png'; // blocked over http; the page's error handler retries over https
                await done; out.httpPicture = img.naturalWidth + ' ' + img.src.slice(0, 8); img.remove();
                out.picture = await window.native.call('image.save', { url: 'http://httpbin.org/image/jpeg' }).catch(e => 'FAILED ' + e);
                out.reader = httpsHtml('<img src="http://httpbin.org/image/png" srcset="http://a.com/1.jpg 1x, http://192.168.1.2/2.jpg 2x"><video poster="http://b.org/p.jpg"></video>');
                // an episode on an http address plays over https; one on an http-only site says why it can't
                const ep = async url => { const p = new Promise(res => { const off = window.native.on('audio', s => { if (s.type === 'loadedmetadata' || s.type === 'error') res(s.type + ' ' + s.url + (s.error ? ' ' + s.error : '')); }); setTimeout(() => res('timeout'), 15000); });
                  await window.native.call('audio.load', { url, dl: 'st-ep', gen: 0, at: 0, rate: 1 }); const r = await p; await window.native.call('audio.unload'); return r; };
                out.episodes = [];
                for (const u of \(json(checkEpisodes)).split('\\n').map(x => x.trim()).filter(Boolean)) out.episodes.push((await ep(u)).slice(0, 60));
                out.episodeHttpOnly = await ep('http://httpforever.com/episode.mp3');
                // a background download of an http episode runs over https
                const dl = new Promise(res => { window.native.on('download', x => { if (x.key === 'st-https' && (x.p > 0 || x.state !== 'progress')) res(x.state + ' ' + (x.p || 0) + (x.error ? ' ' + x.error : '')); }); setTimeout(() => res('timeout'), 20000); });
                await window.native.call('download.start', { key: 'st-https', url: 'http://sphinx.acast.com/p/open/s/6317334a1d831c0012694122/e/6b03e7e05b787c2d4bede0f7/media.mp3' });
                out.download = await dl; await window.native.call('download.remove', { key: 'st-https' });
                return JSON.stringify(out);
                """
                let https = (try? await web.callAsyncJavaScript(httpsJS, contentWorld: .page)) as? String ?? "null"
                NSLog("SELFTEST https-net %@", https)
            }
            let h = hosts(audio)
            // the app's own fetch (APP_FETCH): a feed can only load through it (a direct fetch is blocked by CORS); then a
            // refresh of the self-test's feeds, one of them on an http address the app must ask for over https
            let fetchJS = """
            const B = \(json(h.base)), T = \(json(h.tls));
            const out = {};
            try { out.feed = { app: APP_FETCH, result: await fetchText(B + 'news.xml', t => parseFeed(t, B + 'news.xml').items.length) }; } catch (e) { out.feed = e.message; }
            try { out.page = { app: APP_FETCH, result: await fetchText(B + 'article.html', t => /<html/i.test(t)) }; } catch (e) { out.page = e.message; }
            try { await fetchText(B + 'no-such-page-feedme-selftest'); out.missing = 'loaded?'; } catch (e) { out.missing = e.message; }
            // a new install's first-launch topics (their feeds are on the internet): none taken; the self-test's feeds instead
            if (AC.welcome) { document.querySelectorAll('#w-list input[data-u]').forEach(i => { i.checked = false; }); welcomeDone(); }
            while (S.refreshing) await new Promise(r => setTimeout(r, 300));
            const mine = [[B + 'news.xml', 'Self-test news'], [T + 'news2.xml', 'Self-test news over https']]
              .map(([url, title]) => S.feeds.find(f => f.url === url) || { id: hash(url), url, title, folder: '', siteUrl: '', error: '' });
            mine.forEach(f => { if (!S.feeds.includes(f)) S.feeds.push(f); delete f.error; }); buildFeedMap(); saveFeeds();
            await refreshAll(mine, { quiet: true });
            out.feeds = mine.length;
            out.failed = mine.filter(f => f.error).map(f => f.url + ': ' + f.error);
            out.refreshed = mine.filter(f => !f.error).length;
            out.articles = [...S.articles.values()].filter(a => mine.some(f => f.id === a.feedId)).length;
            return JSON.stringify(out);
            """
            let fetched = (try? await web.callAsyncJavaScript(fetchJS, contentWorld: .page)) as? String ?? "null"
            NSLog("SELFTEST fetch %@", fetched)
            // no plain http off the device (ATS): http feeds, redirects, pictures and episodes go over https instead, and
            // a site with no https says so plainly. feedme.localhost is the media server, which answers https too (with
            // a certificate selftest-sim.sh adds to the simulator); the page's server has no https at all.
            let httpsJS = """
            const T = \(json(h.tls)), TS = \(json(h.tls.replacingOccurrences(of: "http://", with: "https://"))), PLAIN = \(json(h.plain));
            const out = { feeds: {} };
            try { const n = await fetchText(T + 'news2.xml', t => parseFeed(t, T + 'news2.xml').items.length); out.feeds[T + 'news2.xml'] = (APP_FETCH ? 'app ' : 'direct ') + n + ' items'; } catch (e) { out.feeds[T + 'news2.xml'] = 'FAILED ' + e.message; }
            try { out.finalUrl = (await window.native.call('fetch', { url: T + 'news2.xml' })).url; } catch (e) { out.finalUrl = 'FAILED ' + e.message; }
            const say = async (k, url) => { try { const x = await window.native.call('fetch', { url }); out[k] = x.status + ' ' + x.url; } catch (e) { out[k] = String(e.message || e); } };
            await say('httpOnly', PLAIN); // no https at all: must say so
            await say('redirect', TS + 'redirect?to=' + encodeURIComponent(T + 'news2.xml')); // to an http address: followed over https
            try { await fetchText(PLAIN); out.httpOnlyPage = 'loaded?'; } catch (e) { out.httpOnlyPage = e.message; }
            out.toHttps = [toHttps('http://example.com/a.jpg'), toHttps('http://127.0.0.1:8/x'), toHttps('http://mac.local/x'), toHttps('http://localhost/x')];
            const img = new Image(); document.body.append(img);
            const done = new Promise(res => { img.onload = res; setTimeout(res, 8000); });
            img.src = T + 'pic.png?' + Date.now(); // blocked over http; the page's error handler retries over https
            await done; out.httpPicture = img.naturalWidth + ' ' + img.src.slice(0, 8); img.remove();
            out.picture = await window.native.call('image.save', { url: T + 'pic.png?save=' + Date.now() }).catch(e => 'FAILED ' + e);
            out.reader = httpsHtml('<img src="http://httpbin.org/image/png" srcset="http://a.com/1.jpg 1x, http://192.168.1.2/2.jpg 2x"><video poster="http://b.org/p.jpg"></video>');
            // an episode on an http address plays over https; one on an http-only site says why it can't
            const ep = async url => { const p = new Promise(res => { const off = window.native.on('audio', s => { if (s.type === 'loadedmetadata' || s.type === 'error') res(s.type + ' ' + s.url + (s.error ? ' ' + s.error : '')); }); setTimeout(() => res('timeout'), 15000); });
              await window.native.call('audio.load', { url, dl: 'st-ep', gen: 0, at: 0, rate: 1 }); const r = await p; await window.native.call('audio.unload'); return r; };
            out.episodes = [(await ep(T + 'episode.m4a')).slice(0, 60)];
            out.episodeHttpOnly = await ep(PLAIN + 'episode.mp3');
            // a background download of an http episode runs over https
            const dl = new Promise(res => { window.native.on('download', x => { if (x.key === 'st-https' && (x.p > 0 || x.state !== 'progress')) res(x.state + ' ' + (x.p || 0) + (x.error ? ' ' + x.error : '')); }); setTimeout(() => res('timeout'), 20000); });
            await window.native.call('download.start', { key: 'st-https', url: T + 'episode2.m4a' });
            out.download = await dl; await window.native.call('download.remove', { key: 'st-https' });
            return JSON.stringify(out);
            """
            let https = (try? await web.callAsyncJavaScript(httpsJS, contentWorld: .page)) as? String ?? "null"
            NSLog("SELFTEST https %@", https)
            // download the episode first: it must then play from the file, and finishing it removes the file
            let dlJS = """
            S.articles.set('selftest', { id: 'selftest', title: 'Self-test episode', audio: \(json(audio)), feedId: null, pos: 0 });
            while (!dlReady) await new Promise(r => setTimeout(r, 100));
            dlStart(S.articles.get('selftest'), false);
            for (let i = 0; i < 40 && DL.get('selftest')?.state !== 'done'; i++) await new Promise(r => setTimeout(r, 250));
            // a web page where audio should be is refused, not saved as a "download"
            const page = \(json(audio)).replace(/[^/]*$/, '');
            const errs = []; window.native.on('download', x => { if (x.key === 'st-html' && x.state === 'error') errs.push(x.error); });
            await window.native.call('download.start', { key: 'st-html', url: page });
            for (let i = 0; i < 20 && !errs.length; i++) await new Promise(r => setTimeout(r, 250));
            // real audio that the server calls text/plain is recognised by its first bytes and kept
            const sniffed = []; window.native.on('download', x => { if (x.key === 'st-sniff' && (x.state === 'done' || x.state === 'error')) sniffed.push(x.state + (x.error ? ': ' + x.error : '')); });
            await window.native.call('download.start', { key: 'st-sniff', url: page + 'audio-labelled-as-text.txt' });
            for (let i = 0; i < 20 && !sniffed.length; i++) await new Promise(r => setTimeout(r, 250));
            await window.native.call('download.remove', { key: 'st-sniff' });
            return JSON.stringify({ episode: DL.get('selftest') || null, htmlPage: errs[0] || 'no error?', htmlListed: (await window.native.call('download.list', { keys: ['st-html'] })).length, audioAsText: sniffed[0] || 'nothing?' });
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
            let reloads = AudioEngine.shared.widgetReloads
            AudioEngine.shared.toggle() // AirPods click: pause
            try? await Task.sleep(for: .seconds(2))
            await log(web, "paused-by-remote")
            // the pause reaches the Listening widget: it went on showing "Playing" when pause()'s own save had written
            // the snapshot without a reload (#45)
            let snap = SharedStore.read(PlayerSnapshot.self, SharedStore.playerKey)
            NSLog("SELFTEST widget-pause %@", AudioEngine.shared.widgetReloads > reloads && snap?.playing == false
                  ? "ok" : "FAILED reloads=\(AudioEngine.shared.widgetReloads - reloads) playing=\(String(describing: snap?.playing))")
            AudioEngine.shared.toggle() // AirPods click: resume
            try? await Task.sleep(for: .seconds(3))
            await log(web, "resumed-by-remote")
            // AVKit's and Picture in Picture's pause buttons pause the shared AVPlayer directly, past AudioEngine.pause():
            // it must stay paused past StreamDoctor's 6 s stall watchdog (#42), and playing it again re-arms the watchdog
            let engine = AudioEngine.shared
            engine.avPlayer.pause()
            try? await Task.sleep(for: .seconds(10))
            await log(web, "paused-by-avkit")
            NSLog("SELFTEST avkit-pause %@", engine.isPaused && engine.intent == .paused
                  ? "ok" : "FAILED paused=\(engine.isPaused) intent=\(engine.intent)")
            engine.avPlayer.play()
            try? await Task.sleep(for: .seconds(2))
            NSLog("SELFTEST avkit-play %@", !engine.isPaused && engine.intent == .playing
                  ? "ok" : "FAILED paused=\(engine.isPaused) intent=\(engine.intent)")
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
            // auto-download the newest episode of a show, save a teaser article in full, clear a played download
            let base = (audioURL ?? "").replacingOccurrences(of: "episode.m4a", with: "")
            let curateJS = """
            const base = \(json(base));
            S.feeds.push({ id: 'st-show', url: base + 'feed.xml', title: 'Self-test show' }); buildFeedMap();
            const others = [...S.articles.values()].filter(a => !a.fullTried); others.forEach(a => a.fullTried = Date.now());
            S.articles.set('st-new', { id: 'st-new', feedId: 'st-show', title: 'Newest', audio: base + 'episode.m4a', date: Date.now() - 1000, pos: 0 });
            S.articles.set('st-old', { id: 'st-old', feedId: 'st-show', title: 'Older', audio: base + 'episode2.m4a', date: Date.now() - 864e5, pos: 0 });
            S.articles.set('st-art', { id: 'st-art', feedId: 'st-show', title: 'Teaser', link: base + 'article.html', date: Date.now(), words: 20, html: '<p>Teaser</p>' });
            S.settings.dlAuto = 1; S.settings.offlineDays = 3;
            await curate();
            for (let i = 0; i < 40 && DL.get('st-new')?.state !== 'done'; i++) await new Promise(r => setTimeout(r, 250));
            // saving articles runs after curate, on its own lock: a run still busy with the fetch step's articles
            // has its list already and won't reach this one, so wait for it, then save
            const busy = saving;
            for (let i = 0; i < 240 && saving; i++) await new Promise(r => setTimeout(r, 250));
            await saveRecent();
            const art = S.articles.get('st-art');
            const out = { newest: DL.get('st-new')?.state || null, older: DL.get('st-old')?.state || null,
              saved: { offline: !!art.offline, words: art.fullWords, pictures: (art.full || '').split('src="feedme-img://').length - 1, shown: fullShown(art), busy, tried: !!art.fullTried } };
            selectArticle('st-art'); await new Promise(r => setTimeout(r, 800));
            const shown = document.querySelector('#rbody img[src^="feedme-img:"]');
            // the reader's pictures are lazy and decode async: give it a few seconds to finish loading
            for (let i = 0; i < 40 && shown && !shown.complete; i++) await new Promise(r => setTimeout(r, 250));
            out.pictureDisplays = shown ? shown.complete && shown.naturalWidth : 'no img';
            S.articles.get('st-new').done = true;
            await curate(); await new Promise(r => setTimeout(r, 1000));
            out.afterPlayed = DL.get('st-new')?.state || null;
            out.nextUnplayed = DL.get('st-old')?.state || null; // newest unplayed is now the older one
            out.usage = document.querySelector('#s-dl-usage').textContent.slice(0, 40);
            others.forEach(a => delete a.fullTried);
            for (let i = 0; i < 40 && DL.get('st-old')?.state === 'progress'; i++) await new Promise(r => setTimeout(r, 250));
            ['st-new', 'st-old', 'st-art'].forEach(id => S.articles.delete(id)); S.feeds = S.feeds.filter(f => f.id !== 'st-show'); buildFeedMap();
            await curate(); // downloads whose episode is gone are removed
            out.testFilesLeft = (await window.native.call('download.all')).done.filter(d => d.key.startsWith('st-')).length;
            // over the space limit nothing new starts
            S.feeds.push({ id: 'st-show', url: base + 'feed.xml', title: 'Self-test show' }); buildFeedMap();
            S.articles.set('st-q', { id: 'st-q', feedId: 'st-show', title: 'Quota', audio: base + 'episode2.m4a?quota', date: Date.now(), pos: 0 });
            const max = S.settings.dlMaxGB; S.settings.dlMaxGB = 0.0003; await curate(); S.settings.dlMaxGB = max;
            out.overLimitStarted = DL.has('st-q');
            S.articles.delete('st-q'); S.feeds = S.feeds.filter(f => f.id !== 'st-show'); buildFeedMap();
            return JSON.stringify(out);
            """
            let curated = (try? await web.callAsyncJavaScript(curateJS, contentWorld: .page)) as? String ?? "null"
            NSLog("SELFTEST curate %@", curated)
            await handoffCheck(web, base: base)
            NSLog("SELFTEST done")
        }
    }

    /// Pocket Handoff and the audio session, scripted (#45). There is no YouTube here (no internet), so the paired
    /// video is told to PocketHandoff directly (`selfTestPair`), and the app's lifecycle steps are AppLifecycle's
    /// own handlers, called in the order iOS calls them. Each logs `SELFTEST handoff-<step> ok` or `… FAILED <why>`.
    private static func handoffCheck(_ web: WKWebView, base: String) async {
        guard let vc = web.navigationDelegate as? WebViewController else { return NSLog("SELFTEST handoff-setup FAILED no controller") }
        let a = AudioEngine.shared, h = PocketHandoff.shared
        let sleep = { (s: Double) in try? await Task.sleep(for: .milliseconds(Int(s * 1000))) }
        func report(_ step: String, _ fails: [String]) {
            NSLog("SELFTEST handoff-%@ %@", step, fails.isEmpty ? "ok" : "FAILED " + fails.joined(separator: "; "))
        }
        func pageGen() async -> Int { (try? await web.evaluateJavaScript("P.el._gen", contentWorld: .page)) as? Int ?? -99 }
        func pair(_ t: Double) { h.selfTestPair(audioId: "st-pod", audioUrl: base + "episode.m4a", ytTime: t, playing: true) }
        // the page's mini player: an episode loaded and paused at 5 s (the "previous" a handoff must give back)
        let setup = """
        S.articles.set('st-prev', { id: 'st-prev', title: 'Previous episode', audio: \(json(base + "episode2.m4a")), feedId: null, pos: 5 });
        playEpisode('st-prev', { at: 5 }); true;
        """
        _ = try? await web.evaluateJavaScript(setup, contentWorld: .page)
        await sleep(3)
        a.pause()
        a.seek(to: 5)
        await sleep(1)
        let gen0 = await pageGen()
        report("setup", a.currentKey == "st-prev" && a.isPaused ? [] : ["key=\(a.currentKey ?? "-") paused=\(a.isPaused)"])

        // 1. Control Center with a paired video playing: resign, then active again. The warm-up is cancelled and the
        // player gets back its episode: same key, number, place and Now Playing (#45, the Control Center bug)
        pair(20); a.setWebVideoActive(true)
        vc.lifecycle.appWillResignActive()
        await sleep(1.5)
        var f: [String] = []
        if !h.isPrepared { f.append("phase=\(h.phase.name)") }
        if a.currentKey != "st-pod" || !a.warming { f.append("warm key=\(a.currentKey ?? "-") warming=\(a.warming)") }
        if a.volume > 0.01 { f.append("audible while prepared v=\(a.volume)") }
        if a.remoteCommandsEnabled { f.append("remote commands on while prepared") }
        if SharedStore.read(PlayerSnapshot.self, SharedStore.playerKey)?.episode.id != "st-prev" { f.append("widget changed while prepared") }
        vc.lifecycle.appDidBecomeActive()
        await sleep(1.5)
        let st = a.state()
        if h.phase != .idle { f.append("after: phase=\(h.phase.name)") }
        if a.currentKey != "st-prev" { f.append("after: key=\(a.currentKey ?? "-")") }
        if st["gen"] as? Int != gen0 { f.append("after: gen=\(st["gen"] ?? "-") page=\(gen0)") }
        if abs(a.currentPosition - 5) > 1.5 { f.append("after: t=\(a.currentPosition)") }
        if !a.isPaused { f.append("after: playing") }
        if SharedStore.read(PlayerSnapshot.self, SharedStore.playerKey)?.episode.id != "st-prev" { f.append("after: widget") }
        report("control-center", f)

        // 2. the paired handoff, three lock/unlock cycles, as on the device: lock (resign, a 30 ms blip back to active on
        // the second, then background), the episode plays where the video was; Lock Screen pause and play; unlock to the
        // video: the episode fades out, the video gets the audio, the player gets back its episode
        for cycle in 1...3 {
            let yt = Double(10 + cycle * 10)
            pair(yt); a.setWebVideoActive(true)
            vc.lifecycle.appWillResignActive()
            if cycle == 2 { await sleep(0.03); vc.lifecycle.appDidBecomeActive() } // the Side-Button resign-then-active blip
            await sleep(0.03)
            vc.lifecycle.appBackground()
            await sleep(3)
            f = []
            if !h.isActive { f.append("phase=\(h.phase.name)") }
            if a.currentKey != "st-pod" || a.isPaused || a.intent != .playing { f.append("key=\(a.currentKey ?? "-") paused=\(a.isPaused) intent=\(a.intent)") }
            if a.volume < 0.99 { f.append("not faded in v=\(a.volume)") }
            if !(yt - 1.5...yt + 4.5).contains(a.currentPosition) { f.append("t=\(Int(a.currentPosition)) for video at \(Int(yt))") }
            if h.hasBgTask { f.append("background task still held after audio rendered") }
            if a.nowPlayingTitle != "Self-test pair" || !a.remoteCommandsEnabled { f.append("now playing=\(a.nowPlayingTitle ?? "nil") remote=\(a.remoteCommandsEnabled)") }
            if cycle == 2 {
                a.pause(userInitiated: true) // the Lock Screen's pause (the remote command's target)
                await sleep(1)
                if !a.isPaused || a.intent != .paused { f.append("lock-screen pause") }
                a.play()
                await sleep(2)
                if a.isPaused || a.intent != .playing { f.append("lock-screen play") }
            }
            vc.lifecycle.appDidBecomeActive()
            await sleep(2)
            if h.phase != .idle { f.append("after: phase=\(h.phase.name)") }
            if !a.isYieldedToWeb || !a.isPaused || a.intent != .paused { f.append("after: yielded=\(a.isYieldedToWeb) paused=\(a.isPaused)") }
            if a.currentKey != "st-prev" || a.state()["gen"] as? Int != gen0 { f.append("after: key=\(a.currentKey ?? "-") gen=\(a.state()["gen"] ?? "-")") }
            report("cycle\(cycle)", f)
        }

        // 3. the audio session: a call (began, then ended with shouldResume), WebKit taking it for a video (began,
        // never ended), AirPods out, and a media-services reset
        a.setWebVideoActive(false)
        a.play()
        await sleep(2)
        let post = { (type: AVAudioSession.InterruptionType, resume: Bool) in
            var info: [AnyHashable: Any] = [AVAudioSessionInterruptionTypeKey: type.rawValue]
            if type == .ended { info[AVAudioSessionInterruptionOptionKey] = resume ? AVAudioSession.InterruptionOptions.shouldResume.rawValue : UInt(0) }
            NotificationCenter.default.post(name: AVAudioSession.interruptionNotification, object: AVAudioSession.sharedInstance(), userInfo: info)
        }
        f = []
        post(.began, false); await sleep(0.3)
        if a.session != .interrupted { f.append("call began: session=\(a.session)") }
        a.avPlayer.pause() // as iOS does
        await sleep(1.5)
        if a.intent != .playing { f.append("a call's pause changed the intent") }
        post(.ended, true); await sleep(2)
        if a.session != .app || a.isPaused { f.append("call ended: session=\(a.session) paused=\(a.isPaused)") }
        report("interruption", f)
        f = []
        a.pause()
        a.setWebVideoActive(true)
        post(.began, false); await sleep(0.3)
        if a.session != .webKit { f.append("session=\(a.session)") }
        report("webkit-took-session", f)
        a.setWebVideoActive(false)
        a.play(); await sleep(2)
        f = []
        NotificationCenter.default.post(name: AVAudioSession.routeChangeNotification, object: AVAudioSession.sharedInstance(),
                                        userInfo: [AVAudioSessionRouteChangeReasonKey: AVAudioSession.RouteChangeReason.oldDeviceUnavailable.rawValue])
        await sleep(1)
        if !a.isPaused || a.intent != .paused { f.append("still playing after AirPods out") }
        report("airpods-out", f)
        a.play(); await sleep(2)
        f = []
        let before = a.avPlayer, t0 = a.currentPosition
        NotificationCenter.default.post(name: AVAudioSession.mediaServicesWereResetNotification, object: AVAudioSession.sharedInstance())
        await sleep(4)
        if a.avPlayer === before { f.append("same AVPlayer") }
        if a.isPaused || a.currentKey != "st-prev" || a.currentPosition < t0 { f.append("paused=\(a.isPaused) key=\(a.currentKey ?? "-") t=\(Int(a.currentPosition)) from \(Int(t0))") }
        report("media-reset", f)

        // 4. WebKit's Picture in Picture of web video (YouTube's player), allowed again: nothing may suspend or pause web
        // media under a PiP window (#45's black window). The simulator has no PiP (isPictureInPictureSupported() is
        // false), so a video in a frame from another origin (as YouTube's player is) plays for real, WebPiP's script in
        // it must see it, and the PiP window is reported through WebPiP's own handler, as the script would report it.
        report("web-pip-allowed", web.configuration.allowsPictureInPictureMediaPlayback ? [] : ["WebKit PiP off"])
        let pip = vc.lifecycle.webPiP
        func reportPiP(_ on: Bool) async {
            _ = try? await web.evaluateJavaScript("window.webkit.messageHandlers.feedmePiP.postMessage({ id: 'selftest', pip: \(on), playing: true }); true",
                                                  in: nil, contentWorld: WebPiP.world)
            await sleep(0.3)
        }
        func webMediaKept(_ when: String, _ f: inout [String]) {
            if vc.lifecycle.webMediaSuspended { f.append("\(when): web media suspended") }
            if pip.selfTestFramesPlaying < 1 { f.append("\(when): the frame's video stopped") }
        }
        a.pause()
        a.setWebVideoActive(true) // as the page does when YouTube's player starts
        _ = try? await web.evaluateJavaScript("""
            const f = document.createElement('iframe'); f.id = 'st-pipframe'; f.src = \(json(base + "pipframe.html"));
            f.style.cssText = 'position:fixed;left:0;top:0;width:200px;height:120px;z-index:999'; document.body.append(f); true
            """, contentWorld: .page)
        for _ in 0..<40 where pip.selfTestFramesPlaying < 1 { await sleep(0.25) }
        f = []
        if pip.selfTestFramesPlaying < 1 { f.append("no frame reported its video playing") }
        let pageSees = (try? await web.evaluateJavaScript("String(typeof window.webkit?.messageHandlers?.feedmePiP)", contentWorld: .page)) as? String
        if pageSees != "undefined" { f.append("the page's own scripts see WebPiP's handler (\(pageSees ?? "-"))") }
        if pip.active { f.append("PiP active before any") }
        report("web-pip-frames", f)

        // unpaired, no PiP: leaving doesn't pause or suspend the video here (WebKit pauses it itself, after its PiP had
        // its chance to start)
        h.reset()
        vc.lifecycle.appWillResignActive()
        await sleep(0.05)
        vc.lifecycle.appBackground()
        await sleep(1.5)
        f = []
        webMediaKept("unpaired background", &f)
        vc.lifecycle.appDidBecomeActive()
        await sleep(0.5)
        report("web-pip-unpaired-bg", f)

        // a paired video in PiP as the app leaves: no handoff, no suspend, through a second background event (the
        // device's `bg seq=22`) and a Control Center resign; the podcast stays paused, and the Listening widget and Now
        // Playing don't claim it plays
        pair(30)
        a.setWebVideoActive(true)
        await reportPiP(true)
        f = []
        if !pip.active { f.append("PiP not active after its report") }
        vc.lifecycle.appWillResignActive()
        await sleep(0.05)
        if h.phase != .idle { f.append("resign prepared a handoff (\(h.phase.name))") }
        vc.lifecycle.appBackground()
        await sleep(0.5)
        if h.phase != .idle { f.append("background handed off (\(h.phase.name))") }
        vc.lifecycle.appBackground()
        await sleep(0.3)
        vc.lifecycle.appWillResignActive()
        await sleep(1.5)
        webMediaKept("in PiP", &f)
        if h.phase != .idle { f.append("after: phase=\(h.phase.name)") }
        if !a.isPaused || a.intent != .paused { f.append("the podcast plays under PiP") }
        if SharedStore.read(PlayerSnapshot.self, SharedStore.playerKey)?.playing == true { f.append("the Listening widget shows the podcast playing") }
        if a.nowPlayingTitle != nil || a.remoteCommandsEnabled { f.append("Now Playing is the podcast's (\(a.nowPlayingTitle ?? "-"), remote=\(a.remoteCommandsEnabled))") }
        report("web-pip-kept", f)

        // PiP's restore button: back in the app, the video plays on inline
        vc.lifecycle.appDidBecomeActive()
        await reportPiP(false)
        await sleep(1)
        f = []
        if pip.active { f.append("PiP still active") }
        webMediaKept("restored", &f)
        if h.phase != .idle { f.append("phase=\(h.phase.name)") }
        report("web-pip-restore", f)

        // PiP reported only after a handoff had suspended web media (the report trails WebKit's PiP start): unsuspended
        pair(40)
        a.setWebVideoActive(true)
        vc.lifecycle.appWillResignActive()
        await sleep(0.05)
        vc.lifecycle.appBackground()
        await sleep(1)
        f = []
        if !vc.lifecycle.webMediaSuspended { f.append("the handoff didn't suspend web media") }
        await reportPiP(true)
        if vc.lifecycle.webMediaSuspended { f.append("still suspended under PiP") }
        await reportPiP(false)
        vc.lifecycle.appDidBecomeActive()
        await sleep(2)
        report("web-pip-late", f)
        _ = try? await web.evaluateJavaScript("document.getElementById('st-pipframe')?.remove(); true", contentWorld: .page)
        await sleep(0.5)
        a.setWebVideoActive(false)
        a.unload()
        h.reset()
        _ = try? await web.evaluateJavaScript("S.articles.delete('st-prev'); true", contentWorld: .page)
    }

    /// The bundled page (`-FeedMeBundleTest <phase>`, see selftest-sim.sh): where it runs, what it found (the
    /// first-launch offer), and markers that must survive a relaunch. Phase `signed` hands the app a made-up Home
    /// Assistant sign-in (no network: it is only kept), so the next install (`reinstall`) can check it is dropped.
    static func bundleCheck(_ web: WKWebView) {
        guard let phase = UserDefaults.standard.string(forKey: "FeedMeBundleTest") else { return }
        Task {
            let js = """
            for (let i = 0; i < 100 && !S.ready; i++) await new Promise(r => setTimeout(r, 100));
            // a new install shows the first-launch topics: take the ones ticked, as a person tapping Follow would
            if (AC.welcome?.topics) welcomeDone();
            const req = r => new Promise((ok, no) => { r.onsuccess = () => ok(r.result); r.onerror = () => no(r.error); });
            const kv = await new Promise((ok, no) => { const r = indexedDB.open('selftest', 1); r.onupgradeneeded = () => r.result.createObjectStore('kv'); r.onsuccess = () => ok(r.result); r.onerror = () => no(r.error); });
            const out = { phase, href: location.href, origin: location.origin, secure: isSecureContext, ready: !!S.ready,
              version: document.querySelector('meta[name=feedme-version]').content, sw: !!navigator.serviceWorker?.controller,
              feeds: S.feeds.length, firstFeed: S.feeds[0]?.title, articles: S.articles.size, fontSize: S.settings.fontSize, theme: S.settings.theme,
              ha: localStorage.getItem('feedme.ha'), nativeHA: window.native.ha || null, signedIn: !!(await window.native.call('auth.state').catch(() => ({}))).signedIn,
              offerOld: localStorage.getItem('feedme.offerOld'), lsMarker: localStorage.getItem('selftest.marker'),
              idbMarker: (await req(kv.transaction('kv').objectStore('kv').get('marker'))) || null };
            // Verify the nonce CSP blocks an un-nonced inline <script> injected into the bundled page.
            window.__cspRan = false;
            const cspProbe = document.createElement('script'); cspProbe.textContent = 'window.__cspRan = true;';
            document.head.append(cspProbe); cspProbe.remove();
            out.cspBlocksInline = !window.__cspRan;
            // an http picture (many feeds still use them) from this https-like origin
            if (img) out.httpImage = await new Promise(ok => { const i = new Image(); i.onload = () => ok(i.naturalWidth); i.onerror = () => ok('blocked'); i.src = img + '?' + Date.now(); });
            if (phase === 'fresh') {
              const stamp = phase + ' ' + Date.now();
              localStorage.setItem('selftest.marker', stamp);
              await new Promise(ok => { const tx = kv.transaction('kv', 'readwrite'); tx.objectStore('kv').put(stamp, 'marker'); tx.oncomplete = ok; });
              out.wrote = stamp;
            }
            kv.close();
            if (phase === 'signed' && !out.signedIn) {
              // a sign-in the app keeps in its Keychain (revoke: false, so dropping it later sends nothing)
              out.adopt = await window.native.call('auth.adopt', { refresh_token: 'selftest-rt', clientId: 'https://ha.invalid/', ha: 'https://ha.invalid', revoke: false }).catch(e => String(e));
            }
            return JSON.stringify(out);
            """
            let out = (try? await web.callAsyncJavaScript(js, arguments: ["phase": phase, "img": UserDefaults.standard.string(forKey: "FeedMeSelfTestImage") ?? ""], contentWorld: .page)) as? String ?? "null"
            NSLog("SELFTEST bundle %@", out)
            try? await Task.sleep(for: .seconds(3)) // let WebKit write localStorage to disk before the script quits the app
            NSLog("SELFTEST bundle-done")
        }
    }

    /// `-FeedMeYTTest <video id>` (with `-ytWrapper <copy of site/yt.html>` until the public page is up): first the old
    /// way, YouTube's player straight in this page (error 153 expected on the bundled page), then the video in the
    /// reader through the player page, with play and pause sent through it. Logs `SELFTEST yt-…` lines.
    private static var ytStarted = false
    static func ytCheck(_ web: WKWebView) {
        guard let vid = UserDefaults.standard.string(forKey: "FeedMeYTTest"), !ytStarted else { return }
        ytStarted = true
        Task {
            let js = """
            for (let i = 0; i < 100 && !S.ready; i++) await new Promise(r => setTimeout(r, 100));
            const wait = ms => new Promise(r => setTimeout(r, ms));
            const out = { origin: location.origin, wrapper: YT_WRAP };
            // 1. the old way: YouTube's player as a frame of this page, asked for its events
            const f = document.createElement('iframe');
            f.src = 'https://www.youtube-nocookie.com/embed/' + vid + '?rel=0&playsinline=1&enablejsapi=1&autoplay=1&mute=1';
            f.allow = YT_ALLOW; f.referrerPolicy = 'strict-origin-when-cross-origin'; f.style.cssText = 'position:fixed;left:0;top:0;width:320px;height:180px;z-index:99';
            const direct = []; const on = e => { if (e.source === f.contentWindow) { try { const m = JSON.parse(e.data); if (m.event !== 'infoDelivery' || m.info?.playerState != null) direct.push(m.event + ':' + JSON.stringify(m.info?.playerState ?? m.info ?? null).slice(0, 40)); } catch {} } };
            addEventListener('message', on); document.body.append(f);
            for (let i = 0; i < 60; i++) { await wait(250); f.contentWindow?.postMessage(JSON.stringify({ event: 'listening', id: 1, channel: 'widget' }), '*'); f.contentWindow?.postMessage(JSON.stringify({ event: 'command', func: 'addEventListener', args: ['onError'], id: 1, channel: 'widget' }), '*'); }
            await wait(6000);
            out.direct = [...new Set(direct)].slice(0, 12); f.remove(); removeEventListener('message', on);
            // 2. the reader, through the player page
            S.articles.set('st-yt', { id: 'st-yt', feedId: S.feeds[0]?.id, title: 'Self-test video', link: 'https://www.youtube.com/watch?v=' + vid, video: vid, date: Date.now(), html: '<p>Video</p>' });
            selectArticle('st-yt');
            const fr = () => [...YTW.frames.values()].find(x => x.el.isConnected);
            const snap = () => { const x = fr(); const el = document.querySelector('#rbody iframe[data-ytw]'); return { ready: !!el?.dataset.ready, state: x?.state ?? null, t: x ? Math.round(x.t * 10) / 10 : null, d: x?.d || null, error: x?.error || 0, fallback: !!document.querySelector('#rbody .player.ext') }; };
            for (let i = 0; i < 40 && !fr(); i++) await wait(250);
            out.loaded = snap();
            // a podcast "playing" (stand-in) must be paused when the video starts
            const au = P.el, pause = au.pause; let podcastPaused = 0;
            au.paused = false; au.pause = () => { podcastPaused++; au.paused = true; };
            ytSend('play'); // as a tap on play would
            for (let i = 0; i < 60 && fr()?.state !== 1; i++) await wait(250);
            await wait(4000); out.playing = { ...snap(), podcastPaused }; au.pause = pause; au.paused = true;
            ytSend('pause'); await wait(2000); out.paused = snap();
            ytSend('seek', { t: 10 }); ytSend('play'); await wait(3000); out.resumed = snap();
            au.dispatchEvent(new Event('play')); await wait(2000); out.podcastStarted = snap(); // the video pauses
            // a YouTube iframe inside an article's own HTML
            S.articles.set('st-yt2', { id: 'st-yt2', feedId: S.feeds[0]?.id, title: 'Self-test embed', link: 'https://example.com/', date: Date.now(),
              html: sanitize('<p>Embed</p><iframe src="https://www.youtube.com/embed/' + vid + '?start=5"></iframe>', 'https://example.com/').html });
            selectArticle('st-yt2'); await wait(6000);
            if (!document.querySelector('#rbody .content iframe')?.dataset.ready) await wait(15000); // a page that never loads
            const em = document.querySelector('#rbody .content iframe');
            out.embed = { src: em?.getAttribute('src') || null, ready: !!em?.dataset.ready, state: [...YTW.frames.values()].find(x => x.el === em)?.state ?? null, fallback: !!document.querySelector('#rbody .content .player.ext') };
            ['st-yt', 'st-yt2'].forEach(id => S.articles.delete(id));
            return JSON.stringify(out);
            """
            let out = (try? await web.callAsyncJavaScript(js, arguments: ["vid": vid], contentWorld: .page)) as? String ?? "null"
            NSLog("SELFTEST yt %@", out)
            NSLog("SELFTEST yt-done")
        }
    }

    // (the async evaluateJavaScript traps on a script whose value is undefined, so every script ends in a value)
    private static func log(_ web: WKWebView, _ step: String) async {
        let js = """
        JSON.stringify({ native: !!NATIVE, el: P.el && P.el.constructor.name, id: P.id, src: P.el && P.el.src,
          t: P.el && Math.round(P.el.currentTime * 10) / 10, d: P.el && Math.round(P.el.duration), paused: P.el && P.el.paused,
          mini: document.body.classList.contains('has-mini'), miniTitle: document.querySelector('#mini-title')?.textContent,
          miniSub: document.querySelector('#mini-sub')?.textContent, btn: document.querySelector('#mini-play')?.getAttribute('aria-label'),
          dl: (DL.get('selftest') || {}).state || null, done: !!S.articles.get('selftest')?.done, pos: S.articles.get('selftest')?.pos,
          ready: !!S.ready, feeds: S.feeds.length, playingSetting: S.settings.playing || null })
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

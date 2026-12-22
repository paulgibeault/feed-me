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
    static var discardedMigrations = 0 // migration runs that ended after they were cancelled (WebViewController)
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
            // With NETWORK=1 (-FeedMeNetwork YES) the steps that need the internet run first, as a new install would:
            // NPR, the starter feeds, httpbin, httpforever and acast (fetch-net, https-net). Without it the app runs in
            // its no-internet mode (OfflineGuard.swift) and the same paths are checked on the local servers (fetch, https).
            if network {
                // the app's own fetch: with no proxies a real feed can only load through it (direct is blocked by CORS)
                let fetchJS = """
                const keep = S.settings.proxies; S.settings.proxies = [];
                const out = {};
                try { const r = await fetchVia('https://feeds.npr.org/1001/rss.xml', null, t => t.length); out.feed = r; } catch (e) { out.feed = e.message; }
                try { const r = await fetchVia('https://www.npr.org/', null, t => /<html/i.test(t), { page: true }); out.page = r; } catch (e) { out.page = e.message; }
                try { await fetchVia('https://www.npr.org/no-such-page-feedme-selftest', null); out.missing = 'loaded?'; } catch (e) { out.missing = e.message; }
                // a full refresh of every subscribed feed, as away from home: no proxy at all (with none, the ticked
                // first-launch topics, as a new install would take them, so the starter feeds are what gets refreshed)
                if (!S.feeds.length) { if (!AC.welcome?.topics) welcomeOpen(TOPICS(), { topics: true }); welcomeDone(); }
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
                NSLog("SELFTEST fetch-net %@", fetched)
                // no http to the internet (ATS): http feeds, redirects, pictures and episodes go over https instead,
                // and a site with no https says so plainly
                let httpsJS = """
                const keep = S.settings.proxies; S.settings.proxies = [];
                const out = { feeds: {} };
                const feeds = \(json(checkFeeds)).split('\\n').map(x => x.trim()).filter(Boolean);
                await Promise.all(feeds.map(async u => { try { const r = await fetchVia(u, null, t => parseFeed(t, u).items.length); out.feeds[u] = r.via + ' ' + r.result + ' items'; } catch (e) { out.feeds[u] = 'FAILED ' + e.message; } }));
                const r = await window.native.call('fetch', { url: 'http://www.npr.org/rss/rss.php?id=1001' }); out.finalUrl = r.url;
                const say = async (k, url) => { try { const x = await window.native.call('fetch', { url }); out[k] = x.status + ' ' + x.url; } catch (e) { out[k] = String(e.message || e); } };
                await say('httpOnly', 'http://httpforever.com/'); // no https at all: must say so
                await say('redirect', 'https://httpbin.org/redirect-to?url=http%3A%2F%2Fexample.com%2F'); // followed over https
                try { await fetchVia('http://httpforever.com/', null); out.httpOnlyPage = 'loaded?'; } catch (e) { out.httpOnlyPage = e.message; }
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
                S.settings.proxies = keep;
                return JSON.stringify(out);
                """
                let https = (try? await web.callAsyncJavaScript(httpsJS, contentWorld: .page)) as? String ?? "null"
                NSLog("SELFTEST https-net %@", https)
            }
            let h = hosts(audio)
            // the app's own fetch: with no proxies a feed can only load through it (direct is blocked by CORS); then a
            // refresh of the self-test's feeds, one of them on an http address the app must ask for over https
            let fetchJS = """
            const B = \(json(h.base)), T = \(json(h.tls));
            const keep = S.settings.proxies; S.settings.proxies = [];
            const out = {};
            try { out.feed = await fetchVia(B + 'news.xml', null, t => parseFeed(t, B + 'news.xml').items.length); } catch (e) { out.feed = e.message; }
            try { out.page = await fetchVia(B + 'article.html', null, t => /<html/i.test(t), { page: true }); } catch (e) { out.page = e.message; }
            try { await fetchVia(B + 'no-such-page-feedme-selftest', null); out.missing = 'loaded?'; } catch (e) { out.missing = e.message; }
            // a new install's first-launch topics (their feeds are on the internet): none taken; the self-test's feeds instead
            if (AC.welcome) { document.querySelectorAll('#w-list input[data-u]').forEach(i => { i.checked = false; }); welcomeDone(); }
            while (S.refreshing) await new Promise(r => setTimeout(r, 300));
            const mine = [[B + 'news.xml', 'Self-test news'], [T + 'news2.xml', 'Self-test news over https']]
              .map(([url, title]) => S.feeds.find(f => f.url === url) || { id: hash(url), url, title, folder: '', siteUrl: '', error: '' });
            mine.forEach(f => { if (!S.feeds.includes(f)) S.feeds.push(f); delete f.via; delete f.error; }); buildFeedMap(); saveFeeds();
            await refreshAll(mine, { quiet: true });
            out.feeds = mine.length;
            out.failed = mine.filter(f => f.error).map(f => f.url + ': ' + f.error);
            out.refreshed = mine.filter(f => !f.error).length; out.storedApp = mine.filter(f => f.via === 'app').length;
            out.articles = [...S.articles.values()].filter(a => mine.some(f => f.id === a.feedId)).length;
            S.settings.proxies = keep;
            return JSON.stringify(out);
            """
            let fetched = (try? await web.callAsyncJavaScript(fetchJS, contentWorld: .page)) as? String ?? "null"
            NSLog("SELFTEST fetch %@", fetched)
            // no plain http off the device (ATS): http feeds, redirects, pictures and episodes go over https instead, and
            // a site with no https says so plainly. feedme.localhost is the media server, which answers https too (with
            // a certificate selftest-sim.sh adds to the simulator); the page's server has no https at all.
            let httpsJS = """
            const T = \(json(h.tls)), TS = \(json(h.tls.replacingOccurrences(of: "http://", with: "https://"))), PLAIN = \(json(h.plain));
            const keep = S.settings.proxies; S.settings.proxies = [];
            const out = { feeds: {} };
            try { const r = await fetchVia(T + 'news2.xml', null, t => parseFeed(t, T + 'news2.xml').items.length); out.feeds[T + 'news2.xml'] = r.via + ' ' + r.result + ' items'; } catch (e) { out.feeds[T + 'news2.xml'] = 'FAILED ' + e.message; }
            try { out.finalUrl = (await window.native.call('fetch', { url: T + 'news2.xml' })).url; } catch (e) { out.finalUrl = 'FAILED ' + e.message; }
            const say = async (k, url) => { try { const x = await window.native.call('fetch', { url }); out[k] = x.status + ' ' + x.url; } catch (e) { out[k] = String(e.message || e); } };
            await say('httpOnly', PLAIN); // no https at all: must say so
            await say('redirect', TS + 'redirect?to=' + encodeURIComponent(T + 'news2.xml')); // to an http address: followed over https
            try { await fetchVia(PLAIN, null); out.httpOnlyPage = 'loaded?'; } catch (e) { out.httpOnlyPage = e.message; }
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
            S.settings.proxies = keep;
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
            AudioEngine.shared.toggle() // AirPods click: pause
            try? await Task.sleep(for: .seconds(2))
            await log(web, "paused-by-remote")
            AudioEngine.shared.toggle() // AirPods click: resume
            try? await Task.sleep(for: .seconds(3))
            await log(web, "resumed-by-remote")
            // AVKit's and Picture in Picture's pause buttons pause the shared AVPlayer directly, past AudioEngine.pause():
            // it must stay paused past StreamDoctor's 6 s stall watchdog (#42), and playing it again re-arms the watchdog
            let engine = AudioEngine.shared
            engine.avPlayer.pause()
            try? await Task.sleep(for: .seconds(10))
            await log(web, "paused-by-avkit")
            NSLog("SELFTEST avkit-pause %@", engine.isPaused && StreamDoctor.shared.checkpoint.intent == "paused"
                  ? "ok" : "FAILED paused=\(engine.isPaused) intent=\(StreamDoctor.shared.checkpoint.intent)")
            engine.avPlayer.play()
            try? await Task.sleep(for: .seconds(2))
            NSLog("SELFTEST avkit-play %@", !engine.isPaused && StreamDoctor.shared.checkpoint.intent == "playing"
                  ? "ok" : "FAILED paused=\(engine.isPaused) intent=\(StreamDoctor.shared.checkpoint.intent)")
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
            NSLog("SELFTEST done")
        }
    }

    /// The bundled page (`-FeedMeBundleTest <phase>`, see selftest-sim.sh): where it runs, what it found (data moved
    /// over from the HA origin, the first-launch offer), and markers that must survive a relaunch.
    static func bundleCheck(_ web: WKWebView) {
        guard let phase = UserDefaults.standard.string(forKey: "FeedMeBundleTest") else { return }
        Task {
            let js = """
            for (let i = 0; i < 100 && !S.ready; i++) await new Promise(r => setTimeout(r, 100));
            // a new install shows the first-launch topics: take the ones ticked, as a person tapping Follow would
            if (AC.welcome?.topics) welcomeDone();
            const req = r => new Promise((ok, no) => { r.onsuccess = () => ok(r.result); r.onerror = () => no(r.error); });
            const kv = await new Promise((ok, no) => { const r = indexedDB.open('selftest', 1); r.onupgradeneeded = () => r.result.createObjectStore('kv'); r.onsuccess = () => ok(r.result); r.onerror = () => no(r.error); });
            const mig = [...S.articles.values()].filter(a => a.id.startsWith('mig-'));
            const out = { phase, href: location.href, origin: location.origin, secure: isSecureContext, ready: !!S.ready,
              version: document.querySelector('meta[name=feedme-version]').content, sw: !!navigator.serviceWorker?.controller,
              feeds: S.feeds.length, firstFeed: S.feeds[0]?.title, articles: S.articles.size, fontSize: S.settings.fontSize, theme: S.settings.theme,
              ha: localStorage.getItem('feedme.ha'), nativeHA: window.native.ha || null, signedIn: !!(await window.native.call('auth.state').catch(() => ({}))).signedIn, migArticles: mig.length, migRead: mig.filter(a => a.read).length,
              bigKB: Math.round((S.articles.get('mig-big')?.full || '').length / 1024), bigStarred: !!S.articles.get('mig-big')?.starred,
              emoji: S.articles.has('emoji-1') ? S.articles.get('emoji-1').full === '<p>' + '😀🧡'.repeat(35000) + '</p>' && S.articles.get('emoji-1').title === '🍕 Emoji 🍕' : null,
              mig0: S.articles.has('mig-0') ? { read: !!S.articles.get('mig-0').read, title: S.articles.get('mig-0').title, fetchedAgain: S.articles.get('mig-0').fetchedAgain || null } : null,
              offerOld: localStorage.getItem('feedme.offerOld'), beforeMoveFeeds: !!localStorage.getItem('feedme.beforeMove.feedme.feeds'), lsMarker: localStorage.getItem('selftest.marker'),
              idbMarker: (await req(kv.transaction('kv').objectStore('kv').get('marker'))) || null };
            // Verify the nonce CSP blocks an un-nonced inline <script> injected into the bundled page.
            window.__cspRan = false;
            const cspProbe = document.createElement('script'); cspProbe.textContent = 'window.__cspRan = true;';
            document.head.append(cspProbe); cspProbe.remove();
            out.cspBlocksInline = !window.__cspRan;
            // an http picture (many feeds still use them) from this https-like origin
            if (img) out.httpImage = await new Promise(ok => { const i = new Image(); i.onload = () => ok(i.naturalWidth); i.onerror = () => ok('blocked'); i.src = img + '?' + Date.now(); });
            if (phase === 'fresh' || phase === 'migrated') {
              const stamp = phase + ' ' + Date.now();
              localStorage.setItem('selftest.marker', stamp);
              await new Promise(ok => { const tx = kv.transaction('kv', 'readwrite'); tx.objectStore('kv').put(stamp, 'marker'); tx.oncomplete = ok; });
              out.wrote = stamp;
            }
            if (phase === 'slow') {
              // what the skipped launch would have if it fetched the person's feed again: fresh, unread copies of two of
              // the old articles (the retry must keep the old read state, star and saved text)
              const db = await new Promise((ok, no) => { const r = indexedDB.open('feedme'); r.onsuccess = () => ok(r.result); r.onerror = () => no(r.error); });
              await new Promise(ok => {
                const tx = db.transaction('articles', 'readwrite'), st = tx.objectStore('articles'), now = Date.now();
                st.put({ id: 'mig-0', feedId: 'mig-feed', title: 'Fetched again', date: now, lastSeen: now, read: false, html: '<p>fresh</p>', fetchedAgain: true });
                st.put({ id: 'mig-big', feedId: 'mig-feed', title: 'Big cached article', date: now, lastSeen: now, html: '<p>teaser</p>', starred: false });
                tx.oncomplete = ok;
              });
              db.close();
              out.wroteOverlap = true;
            }
            kv.close();
            return JSON.stringify(out);
            """
            let out = (try? await web.callAsyncJavaScript(js, arguments: ["phase": phase, "img": UserDefaults.standard.string(forKey: "FeedMeSelfTestImage") ?? ""], contentWorld: .page)) as? String ?? "null"
            NSLog("SELFTEST bundle %@ migration=%@", out, UserDefaults.standard.string(forKey: Migration.doneKey) ?? "nil")
            if phase == "slow" {
                // the move that timed out is still going: wait for it to end, then the page's storage must be as the
                // page left it, and the move not marked done (so it runs again next launch)
                for _ in 0..<40 where discardedMigrations == 0 { try? await Task.sleep(for: .seconds(1)) }
                let js = "return JSON.stringify({ firstFeed: (JSON.parse(localStorage.getItem('feedme.feeds') || '[]')[0] || {}).title || null, fontSize: (JSON.parse(localStorage.getItem('feedme.settings') || '{}')).fontSize || null })"
                let page = (try? await web.callAsyncJavaScript(js, contentWorld: .page)) as? String ?? "null"
                NSLog("SELFTEST bundle-late {\"discarded\":%d,\"migration\":\"%@\",\"skipped\":%@,\"page\":%@}", discardedMigrations,
                      UserDefaults.standard.string(forKey: Migration.doneKey) ?? "nil", UserDefaults.standard.bool(forKey: Migration.skippedKey) ? "true" : "false", page)
            }
            if phase.hasPrefix("migrated") || phase == "retried" {
                NSLog("SELFTEST bundle-old-origin %@", (try? await Migration(in: web).oldCounts()) ?? "failed")
            }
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
          dl: (DL.get('selftest') || {}).state || null, done: !!S.articles.get('selftest')?.done, pos: S.articles.get('selftest')?.pos, ms: MS })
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

import UIKit
import WebKit

/// One-time copy of the data the app kept while it loaded the page from Home Assistant (origin
/// `https://homeassistant.local`) into the bundled page's origin (`feedme-app://app`), before the page first starts.
///
/// No network is needed: `loadHTMLString(_:baseURL:)` with the old address gives an empty page in the old origin's
/// storage. It exports localStorage and every IndexedDB database as JSON, native pulls that out in chunks, then
/// pushes it into an empty page in the new origin, which writes it. The old data is only read, never changed or
/// removed. Writes never replace anything already in the new origin (localStorage keys that exist are kept,
/// IndexedDB records use `add`), so running it again is harmless. Done is remembered in UserDefaults.
///
/// The export is a JS string (UTF-16) cut into chunks for the bridge. A chunk never ends between the two halves of a
/// surrogate pair (an emoji, say): a lone half can't cross into a Swift String and would arrive as U+FFFD. The import
/// side doesn't cut anything: each Swift chunk is appended whole.
///
/// One exception: if the person chose "Continue without them" after a failed move, the page ran on empty storage and
/// wrote its own defaults (the starter feed list). Skipping lasts for that launch only; the next launch tries again,
/// and that run lets the old localStorage values win over what the skipped launches wrote, keeping each value it
/// replaces under `feedme.beforeMove.<key>`. IndexedDB records that exist in both (an article the skipped launch
/// fetched again, fresh and unread) get the old record's fields on top of the new one's: the old read, done, played
/// position, starred and saved full text win, as the old settings do, and a field only the new copy has stays. (A
/// plain `put` of the old record would do the same for the person's state but drop anything newer the fetch added;
/// copying named fields would tie this file to the page's article format.) Without that the retry would keep the
/// starter feeds and never bring the person's own over, and would lose what they had read.
///
/// A run that was cancelled (timed out, see WebViewController) checks before every step and stops: it never writes
/// into the new origin after that and never marks itself done.
@MainActor
final class Migration: NSObject, WKNavigationDelegate {
    static let doneKey = "FeedMe.migration.ha" // "copied <summary>" | "nothing" ("skipped": builds that skipped for good)
    static let skippedKey = "FeedMe.migration.skipped" // the page has run without the old data ("Continue without them")
    static let oldBase = URL(string: "https://homeassistant.local/local/feed-me/")!
    private static var skippedThisLaunch = false
    static var needed: Bool {
        guard !skippedThisLaunch else { return false }
        let done = UserDefaults.standard.string(forKey: doneKey)
        return done == nil || done == "skipped" // an earlier build's permanent skip: try again too
    }
    static func markDone(_ how: String) {
        UserDefaults.standard.set(how, forKey: doneKey)
        UserDefaults.standard.removeObject(forKey: skippedKey)
    }
    /// "Continue without them": the page starts now without the old data; the next launch tries the move again.
    static func skipForNow() {
        skippedThisLaunch = true
        UserDefaults.standard.set(true, forKey: skippedKey)
    }
    /// The page has already run without the old data, so what's in the new origin is its defaults: the old data wins.
    private static var afterSkip: Bool {
        UserDefaults.standard.bool(forKey: skippedKey) || UserDefaults.standard.string(forKey: doneKey) == "skipped"
    }

    private let web: WKWebView
    private var waiting: CheckedContinuation<Void, Error>?
    private(set) var cancelled = false
    private(set) var importing = false // writing into the new origin (can't be taken back half way)
    private static var chunk: Int { // UTF-16 code units per bridge hop
        #if DEBUG
        let n = UserDefaults.standard.integer(forKey: "FeedMeMigrationChunk") // self-test: many boundaries, some inside emoji
        if n > 1 { return n }
        #endif
        return 1 << 20
    }

    init(in parent: UIView) {
        let config = WKWebViewConfiguration() // the default website data store, shared with the main web view
        config.setURLSchemeHandler(AppScheme.shared, forURLScheme: AppScheme.scheme)
        web = WKWebView(frame: CGRect(x: 0, y: 0, width: 1, height: 1), configuration: config)
        super.init()
        web.navigationDelegate = self
        web.isHidden = true
        parent.addSubview(web) // in a window, so WebKit doesn't throttle its script
    }

    /// Stops this run for good: nothing more is written, it isn't marked done, and its web view leaves the page it was
    /// on (its script stops; an unfinished IndexedDB transaction aborts) and the view hierarchy.
    func cancel() {
        guard !cancelled else { return }
        cancelled = true
        let w = waiting
        waiting = nil
        web.stopLoading()
        web.loadHTMLString("", baseURL: nil)
        web.removeFromSuperview()
        w?.resume(throwing: CancellationError())
    }

    private func live() throws { if cancelled { throw CancellationError() } }

    /// Copies the data if there is any; throws if it couldn't or was cancelled (nothing is marked done then).
    func run() async throws -> String {
        defer { web.removeFromSuperview() }
        #if DEBUG
        if UserDefaults.standard.bool(forKey: "FeedMeSeedHA") { try await seedForTest(); try live() }
        #endif
        let started = Date()
        // 1. the old origin
        try await loadOld()
        try live()
        let found = try await web.callAsyncJavaScript(Self.exportJS, contentWorld: .page) as? [String: Any] ?? [:]
        try live()
        let size = (found["size"] as? NSNumber)?.intValue ?? 0
        guard (found["any"] as? Bool) == true else {
            Self.markDone("nothing")
            NSLog("FeedMe migration: no data in the old origin")
            return "nothing"
        }
        var parts: [String] = []
        var at = 0, shortened = 0
        let n = Self.chunk
        while at < size {
            guard let s = try await web.callAsyncJavaScript(Self.sliceJS, arguments: ["at": at, "n": n], contentWorld: .page) as? String,
                  !s.isEmpty else { throw NativeFetch.FetchError("Export ended early") }
            let len = (s as NSString).length
            if len < n && at + len < size { shortened += 1 }
            parts.append(s); at += len
            try live()
        }
        if shortened > 0 { NSLog("FeedMe migration: %d chunks ended one short, before a surrogate pair", shortened) }
        // 2. the new origin
        try await load { $0.load(URLRequest(url: AppScheme.blank)) }
        try live()
        for p in parts {
            _ = try await web.callAsyncJavaScript("window.__mig = (window.__mig || '') + c; return 1", arguments: ["c": p], contentWorld: .page)
            try live()
        }
        #if DEBUG
        // self-test: a move slower than the timeout (-FeedMeMigrationDelay <seconds>)
        let delay = UserDefaults.standard.double(forKey: "FeedMeMigrationDelay")
        if delay > 0 { try? await Task.sleep(for: .seconds(delay)); try live() }
        #endif
        importing = true
        let result = try await web.callAsyncJavaScript(Self.importJS, arguments: ["afterSkip": Self.afterSkip], contentWorld: .page) as? String ?? "?"
        try live() // cancelled while writing (the last resort of the timeout): not done, so the next launch adds the rest
        let summary = "\(result), \(size / 1024) KB in \(String(format: "%.1f", Date().timeIntervalSince(started))) s"
        Self.markDone("copied " + summary)
        NSLog("FeedMe migration: copied %@", summary)
        return summary
    }

    private func loadOld() async throws {
        try await load { $0.loadHTMLString("<!doctype html><title></title>", baseURL: Self.oldBase) }
    }

    private func load(_ start: (WKWebView) -> Void) async throws {
        try await withCheckedThrowingContinuation { (c: CheckedContinuation<Void, Error>) in
            waiting = c
            start(web)
        }
    }

    // the empty pages make no requests; anything else (there is nothing else) is refused
    func webView(_ webView: WKWebView, decidePolicyFor action: WKNavigationAction, decisionHandler: @escaping (WKNavigationActionPolicy) -> Void) {
        let u = action.request.url
        decisionHandler(u == nil || u == Self.oldBase || u?.scheme == "about" || u.map(AppScheme.isApp) == true ? .allow : .cancel)
    }
    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) { waiting?.resume(); waiting = nil }
    func webViewWebContentProcessDidTerminate(_ webView: WKWebView) { waiting?.resume(throwing: NativeFetch.FetchError("Web content stopped")); waiting = nil }
    func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) { waiting?.resume(throwing: error); waiting = nil }
    func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) { waiting?.resume(throwing: error); waiting = nil }

    /// The next chunk of window.__mig: up to n code units from at, one fewer if the last would be the first half of a
    /// surrogate pair (JSON.stringify escapes lone surrogates, so every high surrogate here has its low one next).
    private static let sliceJS = """
    const s = window.__mig; let end = Math.min(at + n, s.length);
    if (end < s.length && end - 1 > at && (s.charCodeAt(end - 1) & 0xFC00) === 0xD800) end--;
    return s.slice(at, end);
    """

    /// Reads localStorage and every IndexedDB database (schema and records) of this origin into window.__mig.
    private static let exportJS = """
    const req = r => new Promise((ok, no) => { r.onsuccess = () => ok(r.result); r.onerror = () => no(r.error); });
    const out = { ls: {}, idb: [] };
    for (let i = 0; i < localStorage.length; i++) { const k = localStorage.key(i); out.ls[k] = localStorage.getItem(k); }
    const dbs = indexedDB.databases ? await indexedDB.databases() : [];
    for (const { name } of dbs) {
      // no version: an existing database opens as it is, without an upgrade
      const db = await new Promise((ok, no) => { const r = indexedDB.open(name); r.onsuccess = () => ok(r.result); r.onerror = () => no(r.error); r.onblocked = () => no(new Error('blocked')); });
      const d = { name, version: db.version, stores: [] };
      for (const sn of db.objectStoreNames) {
        const st = db.transaction(sn).objectStore(sn);
        const s = { name: sn, keyPath: st.keyPath, autoIncrement: st.autoIncrement,
          indexes: [...st.indexNames].map(n => { const x = st.index(n); return { name: n, keyPath: x.keyPath, unique: x.unique, multiEntry: x.multiEntry }; }) };
        s.values = await req(st.getAll());
        if (st.keyPath === null) s.keys = await req(db.transaction(sn).objectStore(sn).getAllKeys());
        d.stores.push(s);
      }
      db.close(); out.idb.push(d);
    }
    window.__mig = JSON.stringify(out);
    const any = Object.keys(out.ls).length > 0 || out.idb.some(d => d.stores.some(s => s.values.length));
    return { any, size: window.__mig.length };
    """

    /// Writes window.__mig into this origin without replacing anything already here (after a skip: old values win).
    private static let importJS = """
    const m = JSON.parse(window.__mig); delete window.__mig;
    let ls = 0, kept = 0, replaced = 0, recs = 0, merged = 0;
    const plain = v => v !== null && typeof v === 'object' && !Array.isArray(v);
    const keyOf = (v, p) => Array.isArray(p) ? p.map(x => keyOf(v, x)) : p.split('.').reduce((o, k) => o?.[k], v);
    for (const [k, v] of Object.entries(m.ls)) {
      const here = localStorage.getItem(k);
      if (here === null) { localStorage.setItem(k, v); ls++; }
      else if (afterSkip && here !== v) {
        // the page ran without the old data and wrote its defaults: the old value wins, the other is kept aside
        if (localStorage.getItem('feedme.beforeMove.' + k) === null) localStorage.setItem('feedme.beforeMove.' + k, here);
        localStorage.setItem(k, v); replaced++;
      } else kept++;
    }
    if (afterSkip && 'feedme.feeds' in m.ls) localStorage.removeItem('feedme.offerOld'); // not a new install after all
    for (const d of m.idb) {
      const open = v => new Promise((ok, no) => {
        const r = v ? indexedDB.open(d.name, v) : indexedDB.open(d.name);
        r.onupgradeneeded = () => {
          for (const s of d.stores) if (!r.result.objectStoreNames.contains(s.name)) {
            const st = r.result.createObjectStore(s.name, { keyPath: s.keyPath, autoIncrement: s.autoIncrement });
            for (const x of s.indexes) st.createIndex(x.name, x.keyPath, { unique: x.unique, multiEntry: x.multiEntry });
          }
        };
        r.onsuccess = () => ok(r.result); r.onerror = () => no(r.error);
      });
      let db; try { db = await open(d.version); } catch (e) { if (e?.name !== 'VersionError') throw e; db = await open(0); } // already newer here
      for (const s of d.stores) {
        if (!db.objectStoreNames.contains(s.name) || !s.values.length) continue;
        await new Promise((ok, no) => {
          const tx = db.transaction(s.name, 'readwrite'), st = tx.objectStore(s.name);
          s.values.forEach((v, i) => {
            const r = s.keys ? st.add(v, s.keys[i]) : st.add(v);
            r.onsuccess = () => recs++;
            r.onerror = e => {
              e.preventDefault(); e.stopPropagation(); // already here: keep it (a normal run)
              if (!afterSkip || r.error?.name !== 'ConstraintError') return;
              // after a skip the record here is the skipped launch's fresh copy: the old one's fields win
              const key = s.keys ? s.keys[i] : keyOf(v, s.keyPath);
              const g = st.get(key);
              g.onsuccess = () => {
                const here = g.result, nv = plain(here) && plain(v) ? { ...here, ...v } : v;
                const w = s.keys ? st.put(nv, key) : st.put(nv);
                w.onsuccess = () => merged++;
                w.onerror = e => { e.preventDefault(); e.stopPropagation(); }; // (a unique index says no): keep this one
              };
            };
          });
          tx.oncomplete = ok; tx.onabort = () => no(tx.error || new Error('aborted'));
        });
      }
      db.close();
    }
    return `${ls} settings (${kept} kept${replaced ? `, ${replaced} replaced after a skip` : ''}), ${recs} records${merged ? ` (+${merged} merged after a skip)` : ''}`;
    """

    #if DEBUG
    /// Self-test only (`-FeedMeSeedHA YES`): put made-up data in the old origin, as the HA-loaded app left it.
    private func seedForTest() async throws {
        try await loadOld()
        let js = """
        const feed = { id: 'mig-feed', url: 'https://example.invalid/feed.xml', title: 'Migrated feed', lastFetched: Date.now() };
        localStorage.setItem('feedme.feeds', JSON.stringify([feed]));
        localStorage.setItem('feedme.settings', JSON.stringify({ fontSize: 23, theme: 'dark' }));
        // a reserved name that never resolves: the test never talks to a real Home Assistant, and the fake token isn't refused
        localStorage.setItem('feedme.ha', JSON.stringify({ access_token: 'a', refresh_token: 'r', hassUrl: 'https://ha.invalid' }));
        const db = await new Promise((ok, no) => { const r = indexedDB.open('feedme', 1); r.onupgradeneeded = () => r.result.createObjectStore('articles', { keyPath: 'id' }); r.onsuccess = () => ok(r.result); r.onerror = () => no(r.error); });
        const now = Date.now(), big = '<p>' + 'Cached article text. '.repeat(200000) + '</p>'; // ~4 MB
        await new Promise((ok, no) => {
          const tx = db.transaction('articles', 'readwrite'), st = tx.objectStore('articles');
          for (let i = 0; i < 300; i++) st.put({ id: 'mig-' + i, feedId: 'mig-feed', title: 'Migrated ' + i, date: now - i * 36e5, lastSeen: now, read: i % 2 === 0, html: '<p>Item ' + i + '</p>' });
          st.put({ id: 'mig-big', feedId: 'mig-feed', title: 'Big cached article', date: now, lastSeen: now, html: '<p>teaser</p>', full: big, offline: true, starred: true });
          // emoji (UTF-16 surrogate pairs) in a run longer than two export chunks (-FeedMeMigrationChunk, odd): at least
          // one chunk boundary falls inside a pair and must move off it
          st.put({ id: 'emoji-1', feedId: 'mig-feed', title: '🍕 Emoji 🍕', date: now, lastSeen: now, html: '<p>🙂</p>', full: '<p>' + '😀🧡'.repeat(35000) + '</p>' });
          tx.oncomplete = ok; tx.onabort = () => no(tx.error);
        });
        db.close();
        return 1;
        """
        _ = try await web.callAsyncJavaScript(js, contentWorld: .page)
        NSLog("SELFTEST seeded old origin")
    }

    /// Self-test only: what the old origin still holds (the copy must leave it untouched).
    func oldCounts() async throws -> String {
        defer { web.removeFromSuperview() }
        try await loadOld()
        let js = """
        const names = (await indexedDB.databases()).map(d => d.name);
        let articles = null;
        if (names.includes('feedme')) {
          const db = await new Promise((ok, no) => { const r = indexedDB.open('feedme'); r.onsuccess = () => ok(r.result); r.onerror = () => no(r.error); });
          articles = await new Promise(ok => { const q = db.transaction('articles').objectStore('articles').count(); q.onsuccess = () => ok(q.result); });
          db.close();
        }
        return JSON.stringify({ keys: localStorage.length, feeds: JSON.parse(localStorage.getItem('feedme.feeds') || '[]').length, dbs: names, articles });
        """
        return try await web.callAsyncJavaScript(js, contentWorld: .page) as? String ?? "null"
    }
    #endif
}

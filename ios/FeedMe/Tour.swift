#if DEBUG
import UIKit
import WebKit

/// Development-only walk through the screens a new person (or App Review) sees, run with `-FeedMeTour YES` by
/// `scripts/tour-sim.sh`. Each step drives the page the way a tap would, then logs `SELFTEST tour <name>` and holds
/// still for a moment while the script takes a screenshot.
@MainActor
enum Tour {
    private static var started = false

    private struct Step { let name: String; let wait: Double; let js: String }

    private static let steps: [Step] = [
        Step(name: "launch", wait: 1.5, js: ""),
        Step(name: "first-launch", wait: 9, js: ""),
        // the first-launch picker, if there is one: take its defaults, as most people would
        Step(name: "list", wait: 12, js: """
            const w = document.querySelector('#dlg-welcome'); if (w?.open) document.querySelector('#w-go').click();
            """),
        Step(name: "list-scrolled", wait: 1.5, js: "document.querySelector('#list').scrollTop = 900;"),
        Step(name: "article", wait: 3, js: """
            document.querySelector('#list').scrollTop = 0;
            const arts = [...S.articles.values()].filter(a => !a.audio && !a.video && S.feedMap.has(a.feedId)).sort((a, b) => b.date - a.date);
            const a = arts.find(a => a.image) || arts[0]; if (a) selectArticle(a.id);
            """),
        Step(name: "full-article", wait: 8, js: "toggleFull();"),
        Step(name: "episode", wait: 3, js: """
            goBack();
            const a = [...S.articles.values()].filter(a => a.audio && S.feedMap.has(a.feedId)).sort((a, b) => b.date - a.date)[0];
            if (a) selectArticle(a.id);
            """),
        Step(name: "player", wait: 5, js: """
            const a = S.articles.get(S.selectedId); if (a?.audio) { playEpisode(a.id); npShow(); }
            """),
        Step(name: "list-mini-player", wait: 2.5, js: """
            if (playing()) P.el.pause();
            npHide(() => goBack());
            """),
        Step(name: "settings", wait: 2, js: "document.querySelector('#btn-settings').click();"),
        Step(name: "settings-2", wait: 1.5, js: "for (const b of document.querySelectorAll('#dlg-settings, #settings-body')) b.scrollTop = b.scrollHeight / 2 - 300;"),
        Step(name: "settings-3", wait: 1.5, js: "for (const b of document.querySelectorAll('#dlg-settings, #settings-body')) b.scrollTop = b.scrollHeight;"),
        Step(name: "add", wait: 2, js: "document.querySelector('#dlg-settings').close(); openAdd();"),
        Step(name: "starred-empty", wait: 2, js: "document.querySelector('#dlg-add').close(); setView({ type: 'starred' });"),
        Step(name: "landscape", wait: 3, js: "setView({ type: 'all' });"),
        Step(name: "landscape-article", wait: 3, js: """
            const a = [...S.articles.values()].filter(a => !a.audio && !a.video && S.feedMap.has(a.feedId)).sort((a, b) => b.date - a.date)[1]; if (a) selectArticle(a.id);
            """),
    ]

    static func pageLoaded(_ web: WKWebView) {
        guard UserDefaults.standard.bool(forKey: "FeedMeTour"), !started else { return }
        started = true
        Task {
            for _ in 0..<100 {
                if (try? await web.callAsyncJavaScript("return typeof S !== 'undefined' && !!S.ready", contentWorld: .page)) as? Bool == true { break }
                try? await Task.sleep(for: .milliseconds(100))
            }
            for s in steps {
                if s.name == "landscape" { rotate(.landscapeRight) }
                if !s.js.isEmpty {
                    do { _ = try await web.callAsyncJavaScript(s.js, contentWorld: .page) } catch { NSLog("SELFTEST tour-error %@ %@", s.name, error.localizedDescription) }
                }
                try? await Task.sleep(for: .seconds(s.wait))
                NSLog("SELFTEST tour %@", s.name)
                try? await Task.sleep(for: .seconds(1.5)) // the script's screenshot
            }
            rotate(.portrait)
            try? await Task.sleep(for: .seconds(1))
            NSLog("SELFTEST tour-done")
        }
    }

    private static func rotate(_ o: UIInterfaceOrientationMask) {
        guard let scene = UIApplication.shared.connectedScenes.first as? UIWindowScene else { return }
        scene.requestGeometryUpdate(.iOS(interfaceOrientations: o)) { e in NSLog("SELFTEST tour-error rotate %@", e.localizedDescription) }
    }
}
#endif

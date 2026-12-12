#if DEBUG
import SwiftUI
import WebKit
import WidgetKit

/// Development-only driver for the App Store screenshots, run with `-FeedMeStoreShots <demo server>` by
/// `scripts/store-shots.sh`. Everything shown comes from that local server (`scripts/store-demo.py`): made-up feeds,
/// text, pictures, artwork and spoken episodes, so no publisher's name, logo or picture is in a screenshot. The steps
/// themselves are fetched from it too (`shots.json`), so none of the demo content is in the app, not even a Debug build.
/// Each step runs its JavaScript in the page (and optionally a native action), waits, then logs `SELFTEST shot <file>`
/// and holds still while the script takes the screenshot.
@MainActor
enum StoreShots {
    private static var started = false
    private static var overlay: UIViewController?

    private struct Step: Decodable {
        let file: String?       // "01-cards": take a screenshot after this step
        let wait: Double
        let js: String?
        let native: String?     // "widgets" | "close-widgets" | "dark" | "light"
    }

    static func pageLoaded(_ web: WKWebView) {
        guard let s = UserDefaults.standard.string(forKey: "FeedMeStoreShots"), let base = URL(string: s), !started else { return }
        started = true
        Task {
            for _ in 0..<100 {
                if (try? await web.callAsyncJavaScript("return typeof S !== 'undefined' && !!S.ready", contentWorld: .page)) as? Bool == true { break }
                try? await Task.sleep(for: .milliseconds(100))
            }
            let steps: [Step]
            do {
                let (data, _) = try await URLSession.shared.data(from: base.appendingPathComponent("shots.json"))
                steps = try JSONDecoder().decode([Step].self, from: data)
            } catch {
                NSLog("SELFTEST shot-error steps %@", error.localizedDescription)
                return NSLog("SELFTEST shots-done")
            }
            for (i, s) in steps.enumerated() {
                if let n = s.native { native(n, web) }
                if let js = s.js, !js.isEmpty {
                    do {
                        let r = try await web.callAsyncJavaScript(js, arguments: ["base": base.absoluteString], contentWorld: .page)
                        if let r { NSLog("SELFTEST shot-log %d %@", i, "\(r)") }
                    } catch { NSLog("SELFTEST shot-error %d %@", i, error.localizedDescription) }
                }
                try? await Task.sleep(for: .seconds(s.wait))
                if let f = s.file {
                    NSLog("SELFTEST shot %@", f)
                    try? await Task.sleep(for: .seconds(2)) // the script's screenshot
                }
            }
            NSLog("SELFTEST shots-done")
        }
    }

    private static func native(_ action: String, _ web: WKWebView) {
        let window = web.window
        switch action {
        case "dark": window?.overrideUserInterfaceStyle = .dark
        case "light": window?.overrideUserInterfaceStyle = .light
        case "widgets":
            guard let root = window?.rootViewController else { return }
            let vc = ShowcaseController(rootView: WidgetShowcase(screen: window?.bounds.size ?? .zero))
            vc.modalPresentationStyle = .fullScreen
            (root.presentedViewController ?? root).present(vc, animated: false)
            overlay = vc
        case "close-widgets":
            overlay?.dismiss(animated: false); overlay = nil
        default: NSLog("SELFTEST shot-error unknown native step %@", action)
        }
    }
}

/// Full screen, without the home indicator (the Home Screen hides it while nothing is touched).
private final class ShowcaseController: UIHostingController<WidgetShowcase> {
    override var prefersHomeIndicatorAutoHidden: Bool { true }
    override func viewDidAppear(_ animated: Bool) { super.viewDidAppear(animated); setNeedsUpdateOfHomeIndicatorAutoHidden() }
}

/// The app's real widget views (WidgetsShared/WidgetViews.swift), with the entries the widgets would get now (what the
/// page and the player shared through the App Group), laid out at their Home Screen sizes on a plain wallpaper, each
/// with its 16-point content margin, its corner, and the app's name under it, as the Home Screen shows them.
private struct WidgetShowcase: View {
    let screen: CGSize
    private let unread = UnreadEntry.current()
    private let listening = ListeningEntry.current()

    /// Home Screen widget sizes (points) by screen width; others are scaled from the 6.1" ones.
    private var sizes: (small: CGFloat, wide: CGFloat, large: CGFloat) {
        switch Int(screen.width) {
        case 440: return (170, 364, 382) // 6.9"
        case 430, 428: return (170, 364, 382) // 6.7"
        case 414: return (169, 360, 379) // 6.5"
        case 402: return (162, 344, 364)
        case 393, 390: return (158, 338, 354)
        default: let k = screen.width / 393; return (158 * k, 338 * k, 354 * k)
        }
    }

    var body: some View {
        let s = sizes
        let gap = s.wide - 2 * s.small
        ZStack(alignment: .top) {
            LinearGradient(colors: [Color(red: 0.98, green: 0.80, blue: 0.66), Color(red: 0.80, green: 0.72, blue: 0.90),
                                    Color(red: 0.55, green: 0.66, blue: 0.88)], startPoint: .top, endPoint: .bottom)
                .ignoresSafeArea()
            VStack(spacing: 14) {
                tile(ListeningView(entry: listening, family: .systemMedium), CGSize(width: s.wide, height: s.small))
                HStack(spacing: gap) {
                    tile(UnreadView(entry: unread, family: .systemSmall), CGSize(width: s.small, height: s.small))
                    tile(ListeningView(entry: listening, family: .systemSmall), CGSize(width: s.small, height: s.small))
                }
                tile(UnreadView(entry: unread, family: .systemLarge), CGSize(width: s.wide, height: s.large))
            }
            .padding(.top, 16) // below the status bar (the safe area), where the Home Screen's first row is
        }
        .environment(\.colorScheme, .light)
    }

    private func tile(_ v: some View, _ size: CGSize) -> some View {
        VStack(spacing: 5) {
            v.padding(16)
                .frame(width: size.width, height: size.height)
                .background(Color(uiColor: .systemBackground))
                .clipShape(RoundedRectangle(cornerRadius: 22, style: .continuous))
            Text(verbatim: "Feed Me").font(.system(size: 12, weight: .medium)).foregroundStyle(.white)
                .shadow(color: .black.opacity(0.25), radius: 2, y: 1)
        }
    }
}
#endif

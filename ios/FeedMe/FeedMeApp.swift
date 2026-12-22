import SwiftUI

@main
struct FeedMeApp: App {
    @UIApplicationDelegateAdaptor private var delegate: AppDelegate
    @Environment(\.scenePhase) private var phase

    init() {
        Shortcuts.listen() // links shared with "Add to Feed Me" while the app is open
        #if DEBUG
        OfflineGuard.start() // the self-tests' no-internet mode, when asked for (OfflineGuard.swift)
        NativeSelfTest.atLaunch() // self-test: an intent as the app starts (NativeSelfTest.swift)
        #endif
    }

    var body: some Scene {
        WindowGroup {
            ShellView()
                .ignoresSafeArea()
                .onOpenURL { Shortcuts.open($0) } // feedme:// links from the widgets and other apps
        }
        .onChange(of: phase) { _, now in
            if now == .active { Shortcuts.becameActive() } // links shared with "Add to Feed Me" meanwhile
        }
    }
}

final class AppDelegate: NSObject, UIApplicationDelegate {
    /// iOS relaunched the app to finish episode downloads in the background.
    func application(_ application: UIApplication, handleEventsForBackgroundURLSession identifier: String, completionHandler: @escaping () -> Void) {
        Downloads.shared.backgroundCompletion = completionHandler
    }

    /// Connects SceneDelegate so Home Screen Quick Actions work on both cold launch and while already running.
    func application(_ application: UIApplication, configurationForConnecting connectingSceneSession: UISceneSession,
                     options: UIScene.ConnectionOptions) -> UISceneConfiguration {
        if let item = options.shortcutItem {
            Task { @MainActor in Shortcuts.performQuickAction(item.type) }
        }
        let config = UISceneConfiguration(name: nil, sessionRole: connectingSceneSession.role)
        config.delegateClass = SceneDelegate.self
        return config
    }
}

final class SceneDelegate: NSObject, UIWindowSceneDelegate {
    func windowScene(_ windowScene: UIWindowScene, performActionFor shortcutItem: UIApplicationShortcutItem,
                     completionHandler: @escaping (Bool) -> Void) {
        Task { @MainActor in
            completionHandler(Shortcuts.performQuickAction(shortcutItem.type))
        }
    }
}

/// The whole app is the Feed Me page; native code adds audio (and later more) through the bridge.
struct ShellView: UIViewControllerRepresentable {
    func makeUIViewController(context: Context) -> WebViewController { WebViewController() }
    func updateUIViewController(_ vc: WebViewController, context: Context) {}
}

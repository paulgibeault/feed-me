import SwiftUI

@main
struct FeedMeApp: App {
    @UIApplicationDelegateAdaptor private var delegate: AppDelegate
    @Environment(\.scenePhase) private var phase

    init() {
        Shortcuts.listen() // links shared with "Add to Feed Me" while the app is open
        #if DEBUG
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
}

/// The whole app is the Feed Me page; native code adds audio (and later more) through the bridge.
struct ShellView: UIViewControllerRepresentable {
    func makeUIViewController(context: Context) -> WebViewController { WebViewController() }
    func updateUIViewController(_ vc: WebViewController, context: Context) {}
}

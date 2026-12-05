import SwiftUI

@main
struct FeedMeApp: App {
    var body: some Scene {
        WindowGroup {
            ShellView()
                .ignoresSafeArea()
        }
    }
}

/// The whole app is the Feed Me page; native code adds audio (and later more) through the bridge.
struct ShellView: UIViewControllerRepresentable {
    func makeUIViewController(context: Context) -> WebViewController { WebViewController() }
    func updateUIViewController(_ vc: WebViewController, context: Context) {}
}

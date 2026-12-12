import SwiftUI
import UIKit
import UniformTypeIdentifiers

/// "Add to Feed Me" in the share sheet, for a web page or link. A share extension can't open its app, so the link
/// waits in the App Group (SharedStore, which also tells an app that's open) and the app adds it with its usual feed
/// discovery, at once or the next time it comes to the front. Without an App Group the sheet copies the link instead and says to paste it into Feed Me.
final class ShareViewController: UIViewController {
    override func viewDidLoad() {
        super.viewDidLoad()
        let model = ShareModel()
        model.finish = { [weak self] done in
            if done { self?.extensionContext?.completeRequest(returningItems: nil) }
            else { self?.extensionContext?.cancelRequest(withError: CocoaError(.userCancelled)) }
        }
        let host = UIHostingController(rootView: ShareView(model: model))
        addChild(host)
        host.view.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(host.view)
        NSLayoutConstraint.activate([
            host.view.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            host.view.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            host.view.topAnchor.constraint(equalTo: view.topAnchor),
            host.view.bottomAnchor.constraint(equalTo: view.bottomAnchor),
        ])
        host.didMove(toParent: self)
        let items = extensionContext?.inputItems as? [NSExtensionItem] ?? []
        Task { await model.load(items) }
    }
}

@MainActor
final class ShareModel: ObservableObject {
    enum Phase { case loading, ready, saved, copied, noLink }
    @Published var phase = Phase.loading
    @Published var url: URL?
    @Published var title = ""
    var finish: (Bool) -> Void = { _ in }

    func load(_ items: [NSExtensionItem]) async {
        for item in items {
            if title.isEmpty, let t = item.attributedContentText?.string.trimmingCharacters(in: .whitespacesAndNewlines), !t.isEmpty, !t.hasPrefix("http") {
                title = t
            }
            for provider in item.attachments ?? [] {
                if let u = await Self.link(from: provider) { url = u; break }
            }
            if url != nil { break }
        }
        phase = url == nil ? .noLink : .ready
    }

    func add() {
        guard let url else { return }
        if SharedStore.share(url) {
            phase = .saved
        } else {
            UIPasteboard.general.url = url
            phase = .copied
            return // the person reads what to do, then taps Done
        }
        Task {
            try? await Task.sleep(for: .seconds(1.2))
            finish(true)
        }
    }

    /// A web address from a shared URL, or from shared text that contains one.
    private static func link(from p: NSItemProvider) async -> URL? {
        if p.hasItemConformingToTypeIdentifier(UTType.url.identifier) {
            let u: URL? = await withCheckedContinuation { c in _ = p.loadObject(ofClass: URL.self) { u, _ in c.resume(returning: u) } }
            if let u, u.scheme == "http" || u.scheme == "https" { return u }
        }
        if p.hasItemConformingToTypeIdentifier(UTType.plainText.identifier) {
            let s: String? = await withCheckedContinuation { c in _ = p.loadObject(ofClass: String.self) { s, _ in c.resume(returning: s) } }
            if let s, let d = try? NSDataDetector(types: NSTextCheckingResult.CheckingType.link.rawValue),
               let u = d.firstMatch(in: s, range: NSRange(s.startIndex..., in: s))?.url, u.scheme == "http" || u.scheme == "https" {
                return u
            }
        }
        return nil
    }
}

struct ShareView: View {
    @ObservedObject var model: ShareModel

    var body: some View {
        NavigationStack {
            VStack(spacing: 18) {
                switch model.phase {
                case .loading:
                    ProgressView()
                case .noLink:
                    message("link.badge.plus", "No link to add", "Share a web page, a podcast or a YouTube channel to add it to Feed Me.")
                case .ready:
                    if let url = model.url { linkCard(url) }
                    Text("Feed Me finds the site's feed and subscribes the next time you open it.")
                        .font(.footnote).foregroundStyle(.secondary).multilineTextAlignment(.center)
                case .saved:
                    message("checkmark.circle.fill", "Added", "Open Feed Me to finish subscribing.")
                case .copied:
                    message("doc.on.clipboard", "Link copied", "Open Feed Me, tap Add, and paste it.")
                }
                Spacer(minLength: 0)
            }
            .padding(20)
            .frame(maxWidth: .infinity)
            .navigationTitle("Add to Feed Me")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                if model.phase != .saved {
                    ToolbarItem(placement: .cancellationAction) {
                        Button(model.phase == .copied ? "Done" : "Cancel") { model.finish(model.phase == .copied) }
                    }
                }
                if model.phase == .ready {
                    ToolbarItem(placement: .confirmationAction) {
                        Button("Add") { model.add() }.fontWeight(.semibold)
                    }
                }
            }
        }
    }

    private func linkCard(_ url: URL) -> some View {
        HStack(spacing: 12) {
            Image(systemName: "dot.radiowaves.up.forward")
                .font(.title2).foregroundStyle(.white)
                .frame(width: 48, height: 48)
                .background(RoundedRectangle(cornerRadius: 11, style: .continuous).fill(Color(red: 0.85, green: 0.36, blue: 0.16)))
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 2) {
                Text(model.title.isEmpty ? (url.host() ?? url.absoluteString) : model.title).font(.headline).lineLimit(2)
                Text(url.absoluteString).font(.caption).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
            }
            Spacer(minLength: 0)
        }
        .padding(14)
        .background(RoundedRectangle(cornerRadius: 14, style: .continuous).fill(Color(uiColor: .secondarySystemBackground)))
    }

    private func message(_ symbol: String, _ title: LocalizedStringKey, _ text: LocalizedStringKey) -> some View {
        VStack(spacing: 8) {
            Image(systemName: symbol).font(.system(size: 44)).foregroundStyle(Color(red: 0.85, green: 0.36, blue: 0.16))
                .accessibilityHidden(true)
            Text(title).font(.title3.weight(.semibold))
            Text(text).font(.subheadline).foregroundStyle(.secondary).multilineTextAlignment(.center)
        }
        .padding(.top, 12)
    }
}

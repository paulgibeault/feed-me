import SwiftUI
import UIKit
import UniformTypeIdentifiers

/// "Add to Feed Me" in the iOS share sheet, for web pages, links, YouTube videos/channels, Apple Podcasts,
/// newsletters, or selected show/site names. Previews what was shared right in the share sheet (FeedDiscovery: one
/// fetch, with folder picker and already-subscribed check) and hands it off through the App Group (SharedStore);
/// Feed Me finds the feed and subscribes immediately (or next time it opens). Falls back gracefully when offline or
/// without an App Group.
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
    enum Phase { case loading, ready, searchText, saved, copied, noLink }

    @Published var phase = Phase.loading
    @Published var sharedURL: URL?
    @Published var sharedTitle = ""
    @Published var searchQuery = ""

    @Published var discovering = false
    @Published var candidates: [FeedDiscovery.Candidate] = []
    @Published var selectedID: String = ""
    @Published var artwork: UIImage?
    @Published var discoveryFailed = false

    @Published var existingFolders: [String] = []
    @Published var selectedFolder: String = ""
    @Published var customFolder: String = ""
    @Published var showCustomFolder = false

    private var subscribedNormalized = Set<String>()
    private var discoveryTask: Task<Void, Never>?
    var finish: (Bool) -> Void = { _ in }

    var selectedCandidate: FeedDiscovery.Candidate? {
        candidates.first { $0.id == selectedID } ?? candidates.first
    }

    var effectiveFolder: String {
        showCustomFolder
            ? customFolder.trimmingCharacters(in: .whitespacesAndNewlines)
            : selectedFolder
    }

    var isAlreadySubscribed: Bool {
        if let c = selectedCandidate {
            return subscribedNormalized.contains(FeedDiscovery.normalizedURLString(c.feedURL.absoluteString))
        }
        if let u = sharedURL {
            return subscribedNormalized.contains(FeedDiscovery.normalizedURLString(u.absoluteString))
        }
        return false
    }

    func load(_ items: [NSExtensionItem]) async {
        // Load user's folders and subscribed feed URLs from ShareMeta (separate from PageSnapshot)
        if let meta = SharedStore.read(ShareMeta.self, SharedStore.shareMetaKey) {
            existingFolders = meta.folders
            subscribedNormalized = Set(meta.feedUrls.map(FeedDiscovery.normalizedURLString).filter { !$0.isEmpty })
        }

        var foundURL: URL?
        var fallbackText = ""

        for item in items {
            if sharedTitle.isEmpty,
               let t = item.attributedContentText?.string.trimmingCharacters(in: .whitespacesAndNewlines),
               !t.isEmpty, !t.hasPrefix("http") {
                sharedTitle = t
            }
            for provider in item.attachments ?? [] {
                let extracted = await Self.extract(from: provider)
                if let u = extracted.url {
                    foundURL = u
                    if sharedTitle.isEmpty, let label = extracted.label, !label.isEmpty { sharedTitle = label }
                    break
                }
                if fallbackText.isEmpty, let txt = extracted.plainText, !txt.isEmpty {
                    fallbackText = txt
                }
            }
            if foundURL != nil { break }
        }

        if let url = foundURL {
            sharedURL = url
            phase = .ready
            startDiscovery(for: url)
        } else {
            let q = (fallbackText.isEmpty ? sharedTitle : fallbackText).trimmingCharacters(in: .whitespacesAndNewlines)
            if !q.isEmpty, q.count <= 120 {
                searchQuery = q
                phase = .searchText
            } else {
                phase = .noLink
            }
        }
    }

    private func startDiscovery(for url: URL) {
        discovering = true
        discoveryFailed = false
        discoveryTask?.cancel()
        discoveryTask = Task {
            let found = await FeedDiscovery.discover(url)
            guard !Task.isCancelled else { return }
            discovering = false
            if found.isEmpty {
                discoveryFailed = true
                return
            }
            candidates = found
            selectedID = found[0].id
            // Pre-select a matching existing folder if the user hasn't picked one yet
            if selectedFolder.isEmpty && !showCustomFolder {
                let hint = found[0].kind.defaultFolderHint
                if !hint.isEmpty, let match = existingFolders.first(where: { $0.caseInsensitiveCompare(hint) == .orderedSame }) {
                    selectedFolder = match
                }
            }
            if let artURL = found[0].artworkURL,
               let img = await FeedDiscovery.fetchArtworkImage(artURL),
               !Task.isCancelled, selectedID == found[0].id {
                artwork = img
            }
        }
    }

    func selectCandidate(_ c: FeedDiscovery.Candidate) {
        selectedID = c.id
        artwork = nil
        if let artURL = c.artworkURL {
            Task {
                if let img = await FeedDiscovery.fetchArtworkImage(artURL), selectedID == c.id {
                    artwork = img
                }
            }
        }
    }

    func add() {
        discoveryTask?.cancel()
        let folder = effectiveFolder

        if phase == .searchText {
            if SharedStore.shareSearch(searchQuery, folder: folder) {
                phase = .saved
                dismissSoon()
            } else {
                UIPasteboard.general.string = searchQuery
                phase = .copied
            }
            return
        }

        let targetURL = selectedCandidate?.feedURL ?? sharedURL
        guard let url = targetURL else { return }
        let title = selectedCandidate?.title ?? sharedTitle
        if SharedStore.share(url, folder: folder, title: title) {
            phase = .saved
            dismissSoon()
        } else {
            UIPasteboard.general.url = url
            phase = .copied
        }
    }

    private func dismissSoon() {
        Task {
            try? await Task.sleep(for: .seconds(1.0))
            finish(true)
        }
    }

    private struct Extracted {
        var url: URL?
        var label: String?
        var plainText: String?
    }

    /// Extracts a web URL from a URL attachment or text containing a URL, plus any remaining title/search text.
    private static func extract(from p: NSItemProvider) async -> Extracted {
        if p.hasItemConformingToTypeIdentifier(UTType.url.identifier) {
            let u: URL? = await withCheckedContinuation { c in
                _ = p.loadObject(ofClass: URL.self) { u, _ in c.resume(returning: u) }
            }
            if let u, u.scheme?.lowercased() == "http" || u.scheme?.lowercased() == "https" {
                return Extracted(url: u, label: nil, plainText: nil)
            }
        }
        if p.hasItemConformingToTypeIdentifier(UTType.plainText.identifier) || p.hasItemConformingToTypeIdentifier(UTType.text.identifier) {
            let s: String? = await withCheckedContinuation { c in
                _ = p.loadObject(ofClass: String.self) { s, _ in c.resume(returning: s) }
            }
            if let s {
                let trimmed = s.trimmingCharacters(in: .whitespacesAndNewlines)
                if let d = try? NSDataDetector(types: NSTextCheckingResult.CheckingType.link.rawValue),
                   let match = d.firstMatch(in: trimmed, range: NSRange(trimmed.startIndex..., in: trimmed)),
                   let u = match.url,
                   u.scheme?.lowercased() == "http" || u.scheme?.lowercased() == "https" {
                    // Use non-URL surrounding text as a clean fallback title (e.g. YouTube/Podcasts shares)
                    let ns = trimmed as NSString
                    let withoutURL = ns.replacingCharacters(in: match.range, with: "")
                        .trimmingCharacters(in: CharacterSet.whitespacesAndNewlines.union(CharacterSet(charactersIn: "-–—:|")))
                    return Extracted(url: u, label: withoutURL.isEmpty ? nil : withoutURL, plainText: nil)
                }
                if !trimmed.isEmpty {
                    return Extracted(url: nil, label: nil, plainText: trimmed)
                }
            }
        }
        return Extracted(url: nil, label: nil, plainText: nil)
    }
}

struct ShareView: View {
    @ObservedObject var model: ShareModel
    private let accent = Color(red: 0.85, green: 0.36, blue: 0.16)

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(spacing: 16) {
                    switch model.phase {
                    case .loading:
                        ProgressView().padding(.top, 28)
                    case .noLink:
                        message("link.badge.plus", "Nothing to add", "Share a web page, YouTube video or channel, podcast link, or show name to add it to Feed Me.")
                    case .ready:
                        readyBody
                    case .searchText:
                        searchTextBody
                    case .saved:
                        savedBody
                    case .copied:
                        message("doc.on.clipboard", "Copied", "Open Feed Me, tap Add, and paste it.")
                    }
                }
                .padding(20)
                .frame(maxWidth: .infinity)
            }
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
                        Button(model.isAlreadySubscribed ? "Subscribed" : "Add") { model.add() }
                            .fontWeight(.semibold)
                            .disabled(model.isAlreadySubscribed)
                    }
                } else if model.phase == .searchText {
                    ToolbarItem(placement: .confirmationAction) {
                        Button("Search") { model.add() }.fontWeight(.semibold)
                    }
                }
            }
        }
    }

    @ViewBuilder
    private var readyBody: some View {
        if let cand = model.selectedCandidate {
            feedPreviewCard(cand)
        } else if let url = model.sharedURL {
            rawLinkCard(url)
        }

        if model.candidates.count > 1 {
            VStack(alignment: .leading, spacing: 6) {
                Text("FEEDS ON THIS SITE")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.secondary)
                    .padding(.horizontal, 4)
                VStack(spacing: 0) {
                    ForEach(model.candidates) { c in
                        Button {
                            model.selectCandidate(c)
                        } label: {
                            HStack(spacing: 10) {
                                Image(systemName: model.selectedID == c.id ? "checkmark.circle.fill" : "circle")
                                    .foregroundStyle(model.selectedID == c.id ? accent : .secondary)
                                VStack(alignment: .leading, spacing: 1) {
                                    Text(c.title).font(.subheadline.weight(.medium)).foregroundStyle(.primary).lineLimit(1)
                                    Text(c.feedURL.path.isEmpty ? c.feedURL.absoluteString : c.feedURL.path)
                                        .font(.caption).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
                                }
                                Spacer()
                            }
                            .padding(.vertical, 10)
                            .padding(.horizontal, 12)
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        if c.id != model.candidates.last?.id { Divider().padding(.leading, 38) }
                    }
                }
                .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(Color(uiColor: .secondarySystemBackground)))
            }
        }

        if !model.isAlreadySubscribed {
            folderPicker
        }

        footerHint
    }

    private var searchTextBody: some View {
        VStack(spacing: 14) {
            HStack(spacing: 12) {
                Image(systemName: "magnifyingglass")
                    .font(.title2).foregroundStyle(.white)
                    .frame(width: 48, height: 48)
                    .background(RoundedRectangle(cornerRadius: 11, style: .continuous).fill(accent))
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 2) {
                    Text(model.searchQuery).font(.headline).lineLimit(2)
                    Text("Search podcasts, YouTube channels, and sites in Feed Me")
                        .font(.caption).foregroundStyle(.secondary)
                }
                Spacer(minLength: 0)
            }
            .padding(14)
            .background(RoundedRectangle(cornerRadius: 14, style: .continuous).fill(Color(uiColor: .secondarySystemBackground)))

            folderPicker
        }
    }

    private var savedBody: some View {
        let title = !model.searchQuery.isEmpty ? "Ready to search" : "Added to Feed Me"
        let sub: String = {
            if !model.searchQuery.isEmpty { return "Open Feed Me to browse matches for “\(model.searchQuery)”." }
            let f = model.effectiveFolder
            return f.isEmpty ? "Open Feed Me to finish subscribing." : "Will subscribe into “\(f)” when you open Feed Me."
        }()
        return VStack(spacing: 8) {
            Image(systemName: "checkmark.circle.fill").font(.system(size: 44)).foregroundStyle(accent)
                .accessibilityHidden(true)
            Text(verbatim: title).font(.title3.weight(.semibold))
            Text(verbatim: sub).font(.subheadline).foregroundStyle(.secondary).multilineTextAlignment(.center)
        }
        .padding(.top, 16)
    }

    private func feedPreviewCard(_ c: FeedDiscovery.Candidate) -> some View {
        HStack(spacing: 12) {
            Group {
                if let img = model.artwork {
                    Image(uiImage: img)
                        .resizable()
                        .scaledToFill()
                } else {
                    Image(systemName: c.kind.symbol)
                        .font(.title2).foregroundStyle(.white)
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                        .background(accent)
                }
            }
            .frame(width: 52, height: 52)
            .clipShape(RoundedRectangle(cornerRadius: c.kind == .youtube ? 26 : 12, style: .continuous))
            .accessibilityHidden(true)

            VStack(alignment: .leading, spacing: 3) {
                Text(c.title).font(.headline).lineLimit(2)
                if !c.subtitle.isEmpty {
                    Text(c.subtitle).font(.caption).foregroundStyle(.secondary).lineLimit(2)
                }
                HStack(spacing: 6) {
                    Text(c.kind.label)
                        .font(.caption2.weight(.semibold))
                        .padding(.horizontal, 7).padding(.vertical, 2)
                        .background(Capsule().fill(accent.opacity(0.15)))
                        .foregroundStyle(accent)
                    if c.itemCount > 0 {
                        let unit = c.kind == .podcast ? "episodes" : c.kind == .youtube ? "videos" : "items"
                        Text("\(c.itemCount) \(unit)")
                            .font(.caption2).foregroundStyle(.secondary)
                    }
                    if model.isAlreadySubscribed {
                        Label("Following", systemImage: "checkmark.circle.fill")
                            .font(.caption2.weight(.semibold))
                            .foregroundStyle(.secondary)
                    }
                }
            }
            Spacer(minLength: 0)
        }
        .padding(14)
        .background(RoundedRectangle(cornerRadius: 14, style: .continuous).fill(Color(uiColor: .secondarySystemBackground)))
    }

    private func rawLinkCard(_ url: URL) -> some View {
        HStack(spacing: 12) {
            Image(systemName: "dot.radiowaves.up.forward")
                .font(.title2).foregroundStyle(.white)
                .frame(width: 48, height: 48)
                .background(RoundedRectangle(cornerRadius: 11, style: .continuous).fill(accent))
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 3) {
                Text(model.sharedTitle.isEmpty ? (url.host() ?? url.absoluteString) : model.sharedTitle)
                    .font(.headline).lineLimit(2)
                Text(url.absoluteString)
                    .font(.caption).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
                if model.discovering {
                    HStack(spacing: 6) {
                        ProgressView().controlSize(.mini)
                        Text("Loading preview…").font(.caption).foregroundStyle(.secondary)
                    }
                }
            }
            Spacer(minLength: 0)
        }
        .padding(14)
        .background(RoundedRectangle(cornerRadius: 14, style: .continuous).fill(Color(uiColor: .secondarySystemBackground)))
    }

    private var folderPicker: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("FOLDER")
                .font(.caption.weight(.semibold))
                .foregroundStyle(.secondary)
                .padding(.horizontal, 4)

            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 8) {
                    folderChip("None", selected: !model.showCustomFolder && model.selectedFolder.isEmpty) {
                        model.showCustomFolder = false
                        model.selectedFolder = ""
                    }
                    ForEach(model.existingFolders, id: \.self) { folder in
                        folderChip(folder, selected: !model.showCustomFolder && model.selectedFolder == folder) {
                            model.showCustomFolder = false
                            model.selectedFolder = folder
                        }
                    }
                    folderChip("+ New", selected: model.showCustomFolder) {
                        model.showCustomFolder = true
                    }
                }
                .padding(.vertical, 2)
            }

            if model.showCustomFolder {
                TextField("New folder name", text: $model.customFolder)
                    .textFieldStyle(.roundedBorder)
                    .submitLabel(.done)
            }
        }
    }

    private func folderChip(_ label: String, selected: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(label)
                .font(.subheadline.weight(selected ? .semibold : .regular))
                .padding(.horizontal, 12)
                .padding(.vertical, 7)
                .background(
                    Capsule().fill(selected ? accent.opacity(0.16) : Color(uiColor: .secondarySystemBackground))
                )
                .foregroundStyle(selected ? accent : .primary)
        }
        .buttonStyle(.plain)
    }

    @ViewBuilder
    private var footerHint: some View {
        if model.isAlreadySubscribed {
            Text("You’re already following this feed in Feed Me.")
                .font(.footnote).foregroundStyle(.secondary).multilineTextAlignment(.center)
        } else if let c = model.selectedCandidate {
            Text(c.resolved ? "Tap Add to subscribe the next time you open Feed Me."
                            : "Tap Add and Feed Me finds the feed for this when you open it.")
                .font(.footnote).foregroundStyle(.secondary).multilineTextAlignment(.center)
        } else if model.discoveryFailed {
            Text("Couldn’t load a preview right now — tap Add and Feed Me finds the feed when you open it.")
                .font(.footnote).foregroundStyle(.secondary).multilineTextAlignment(.center)
        } else {
            Text("You can tap Add now or wait a moment for the feed preview.")
                .font(.footnote).foregroundStyle(.secondary).multilineTextAlignment(.center)
        }
    }

    private func message(_ symbol: String, _ title: LocalizedStringKey, _ text: LocalizedStringKey) -> some View {
        VStack(spacing: 8) {
            Image(systemName: symbol).font(.system(size: 44)).foregroundStyle(accent)
                .accessibilityHidden(true)
            Text(title).font(.title3.weight(.semibold))
            Text(text).font(.subheadline).foregroundStyle(.secondary).multilineTextAlignment(.center)
        }
        .padding(.top, 16)
    }
}

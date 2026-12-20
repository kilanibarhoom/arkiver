import UIKit
import SwiftUI
import UniformTypeIdentifiers

/// Entry point when you tap Share → Arkiver in Instagram, TikTok, YouTube, Facebook or X (or Safari with one of their links).
final class ShareViewController: UIViewController {
    private let model = ShareModel()

    override func viewDidLoad() {
        super.viewDidLoad()
        model.finish = { [weak self] in
            self?.extensionContext?.completeRequest(returningItems: nil)
        }
        let host = UIHostingController(rootView: ShareView(model: model))
        addChild(host)
        host.view.frame = view.bounds
        host.view.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        view.addSubview(host.view)
        host.didMove(toParent: self)

        Task { await loadSharedURL() }
    }

    private func loadSharedURL() async {
        let items = extensionContext?.inputItems as? [NSExtensionItem] ?? []
        var found: URL?
        for item in items {
            for provider in item.attachments ?? [] {
                if provider.hasItemConformingToTypeIdentifier(UTType.url.identifier),
                   let url = try? await provider.loadItem(forTypeIdentifier: UTType.url.identifier) as? URL,
                   url.scheme?.hasPrefix("http") == true {
                    found = url
                } else if provider.hasItemConformingToTypeIdentifier(UTType.plainText.identifier),
                          let text = try? await provider.loadItem(forTypeIdentifier: UTType.plainText.identifier) as? String {
                    found = ReelLink.firstURL(in: text)
                }
                if found != nil { break }
            }
            if found == nil, let text = item.attributedContentText?.string {
                found = ReelLink.firstURL(in: text)
            }
            if found != nil { break }
        }
        await MainActor.run {
            model.url = found
            model.loading = false
        }
        if let found {
            let metadata = await ReelMetadataFetcher.fetch(ReelLink.normalized(found))
            await MainActor.run {
                model.metadata = metadata
                model.metadataDone = true
            }
        } else {
            await MainActor.run { model.metadataDone = true }
        }
    }
}

final class ShareModel: ObservableObject {
    @Published var url: URL?
    @Published var loading = true
    @Published var metadata: ReelMetadata?
    @Published var metadataDone = false
    var finish: () -> Void = {}
}

struct ShareView: View {
    @ObservedObject var model: ShareModel
    @StateObject private var store = ReelStore()
    @State private var note = ""
    @State private var savedTo: String?
    @State private var savedWasDuplicate = false
    @State private var saving = false
    @State private var showingNewCategory = false

    var body: some View {
        NavigationStack {
            Group {
                if model.loading {
                    ProgressView()
                } else if let url = model.url, let platform = Platform(url: url) {
                    picker(for: url, platform: platform)
                } else if model.url != nil {
                    ContentUnavailableView("Not a supported link", systemImage: "link.badge.plus",
                                           description: Text("Only Instagram, TikTok, YouTube, Facebook and X links can be saved."))
                } else {
                    ContentUnavailableView("No link found", systemImage: "link.badge.plus",
                                           description: Text("Share a video from Instagram, TikTok, YouTube, Facebook or X to save it."))
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .navigationTitle(model.url.flatMap { Platform(url: $0) }.map { "Save to \($0.name)" } ?? "Save reel")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { model.finish() } }
            }
            .overlay { if let savedTo { SavedBadge(text: savedTo, isDuplicate: savedWasDuplicate) } }
            .sheet(isPresented: $showingNewCategory) {
                let platform = model.url.flatMap { Platform(url: $0) } ?? .instagram
                CategoryEditor(title: "New \(platform.name) category") { name, icon, color in
                    let category = store.addCategory(name: name, icon: icon, color: color, platform: platform)
                    if let url = model.url { save(url, to: category) }
                }
            }
        }
    }

    private func picker(for url: URL, platform: Platform) -> some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                HStack(alignment: .top, spacing: 12) {
                    Group {
                        if let jpeg = model.metadata?.thumbnailJPEG, let image = UIImage(data: jpeg) {
                            Image(uiImage: image).resizable().scaledToFill()
                        } else if !model.metadataDone {
                            ProgressView()
                        } else {
                            PlatformLogo(platform: platform, size: 28)
                        }
                    }
                    .frame(width: 60, height: 80)
                    .background(Color(.secondarySystemBackground))
                    .clipShape(RoundedRectangle(cornerRadius: 8))
                    .overlay(alignment: .bottomTrailing) {
                        // Which tab it will land in.
                        PlatformLogo(platform: platform, size: 14)
                            .padding(5)
                            .background(.regularMaterial, in: Circle())
                            .offset(x: 6, y: 6)
                    }

                    VStack(alignment: .leading, spacing: 4) {
                        Text(model.metadata?.title ?? ReelLink.label(for: url))
                            .font(.subheadline)
                            .lineLimit(3)
                        Text(ReelLink.label(for: url)).font(.caption).foregroundStyle(.secondary)
                    }
                }
                if let existing = store.existingReel(for: url, resolved: model.metadata?.canonicalURL) {
                    let name = store.category(id: existing.categoryID)?.name ?? "Unsorted"
                    Label("Duplicate: already saved in \(name). Picking another category moves it; it's never saved twice.",
                          systemImage: "exclamationmark.triangle.fill")
                        .font(.footnote).foregroundStyle(.orange)
                }
                TextField("Add a note (optional)", text: $note)
                    .textFieldStyle(.roundedBorder)
                Text("Pick a \(platform.name) category").font(.headline)
                CategoryGrid(
                    categories: store.categories(for: platform),
                    selectedID: store.existingReel(for: url, resolved: model.metadata?.canonicalURL)?.categoryID,
                    onPick: { save(url, to: $0) },
                    onNew: { showingNewCategory = true }
                )
            }
            .padding()
        }
    }

    private func save(_ url: URL, to category: ReelCategory) {
        guard !saving else { return }
        saving = true
        Task { @MainActor in
            // Wait briefly for the link check: a short link's real address shows whether it's a duplicate.
            for _ in 0..<30 where !model.metadataDone {
                try? await Task.sleep(for: .milliseconds(100))
            }
            let result = store.save(url: url, resolved: model.metadata?.canonicalURL, categoryID: category.id, note: note)
            if let metadata = model.metadata { store.apply(metadata, to: result.reel.id) }
            withAnimation {
                savedWasDuplicate = result.outcome != .added
                savedTo = store.message(for: result.outcome, categoryID: category.id, platform: result.reel.platform)
            }
            // A duplicate notice stays up a little longer so it can be read.
            try? await Task.sleep(for: .milliseconds(result.outcome == .added ? 700 : 1800))
            model.finish()
        }
    }
}

private struct SavedBadge: View {
    let text: String
    var isDuplicate = false
    var body: some View {
        VStack(spacing: 10) {
            Image(systemName: isDuplicate ? "doc.on.doc.fill" : "checkmark.circle.fill")
                .font(.system(size: 44))
                .foregroundStyle(isDuplicate ? .orange : .green)
            Text(text).font(.headline).multilineTextAlignment(.center)
        }
        .padding(28)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 20))
        .transition(.scale.combined(with: .opacity))
    }
}

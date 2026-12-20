import UIKit
import SwiftUI
import UniformTypeIdentifiers

/// Entry point when you tap Share → Reels in Instagram (or Safari, etc.).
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
    @State private var showingNewCategory = false

    var body: some View {
        NavigationStack {
            Group {
                if model.loading {
                    ProgressView()
                } else if let url = model.url {
                    picker(for: url)
                } else {
                    ContentUnavailableView("No link found", systemImage: "link.badge.plus",
                                           description: Text("Share a reel or post link to save it."))
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .navigationTitle("Save reel")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { model.finish() } }
            }
            .overlay { if let savedTo { SavedBadge(text: savedTo) } }
            .sheet(isPresented: $showingNewCategory) {
                CategoryEditor(title: "New category") { name, icon, color in
                    let category = store.addCategory(name: name, icon: icon, color: color)
                    if let url = model.url { save(url, to: category) }
                }
            }
        }
    }

    private func picker(for url: URL) -> some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                HStack(alignment: .top, spacing: 12) {
                    Group {
                        if let jpeg = model.metadata?.thumbnailJPEG, let image = UIImage(data: jpeg) {
                            Image(uiImage: image).resizable().scaledToFill()
                        } else if !model.metadataDone {
                            ProgressView()
                        } else {
                            Image(systemName: "play.rectangle.fill").foregroundStyle(.pink).font(.title2)
                        }
                    }
                    .frame(width: 60, height: 80)
                    .background(Color(.secondarySystemBackground))
                    .clipShape(RoundedRectangle(cornerRadius: 8))

                    VStack(alignment: .leading, spacing: 4) {
                        Text(model.metadata?.title ?? ReelLink.label(for: url))
                            .font(.subheadline)
                            .lineLimit(3)
                        Text(ReelLink.label(for: url)).font(.caption).foregroundStyle(.secondary)
                    }
                }
                if let existing = store.existingReel(for: url) {
                    let name = store.category(id: existing.categoryID)?.name ?? "Unsorted"
                    Text("Already saved in \(name). Pick a category to move it.")
                        .font(.footnote).foregroundStyle(.orange)
                }
                TextField("Add a note (optional)", text: $note)
                    .textFieldStyle(.roundedBorder)
                Text("Pick a category").font(.headline)
                CategoryGrid(
                    categories: store.categories,
                    selectedID: store.existingReel(for: url)?.categoryID,
                    onPick: { save(url, to: $0) },
                    onNew: { showingNewCategory = true }
                )
            }
            .padding()
        }
    }

    private func save(_ url: URL, to category: ReelCategory) {
        let reel = store.save(url: url, categoryID: category.id, note: note)
        withAnimation { savedTo = "Saved to \(category.name)" }
        Task { @MainActor in
            // Give the thumbnail a moment to arrive; if it doesn't, the app fetches it later.
            for _ in 0..<15 where !model.metadataDone {
                try? await Task.sleep(for: .milliseconds(100))
            }
            if let metadata = model.metadata { store.apply(metadata, to: reel.id) }
            try? await Task.sleep(for: .milliseconds(500))
            model.finish()
        }
    }
}

private struct SavedBadge: View {
    let text: String
    var body: some View {
        VStack(spacing: 10) {
            Image(systemName: "checkmark.circle.fill").font(.system(size: 44)).foregroundStyle(.green)
            Text(text).font(.headline)
        }
        .padding(28)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 20))
        .transition(.scale.combined(with: .opacity))
    }
}

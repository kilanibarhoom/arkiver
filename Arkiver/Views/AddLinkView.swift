import SwiftUI

/// Save a reel by pasting an Instagram, TikTok, YouTube, Facebook or X link (handy when the share sheet isn't an option).
struct AddLinkView: View {
    /// The tab it was opened from: its categories are offered until a link shows which app it is.
    var defaultPlatform: Platform = .instagram
    @EnvironmentObject private var store: ReelStore
    @Environment(\.dismiss) private var dismiss
    @State private var linkText = ""
    @State private var note = ""
    @State private var categoryID: UUID?
    @State private var showingNewCategory = false
    @State private var saving = false
    /// Shown when the link was already saved, so a duplicate is never added silently.
    @State private var duplicateNotice: String?

    private var pasted: URL? { ReelLink.firstURL(in: linkText) }
    /// Only links from the supported apps can be saved.
    private var url: URL? { pasted.flatMap { Platform(url: $0) == nil ? nil : $0 } }
    /// Whose categories to offer: the link's app once there is one, else the tab's.
    private var platform: Platform { url.flatMap { Platform(url: $0) } ?? defaultPlatform }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 18) {
                    VStack(alignment: .leading, spacing: 8) {
                        Text("Link").font(.headline)
                        HStack {
                            TextField("Instagram, TikTok, YouTube, Facebook or X link", text: $linkText)
                                .textInputAutocapitalization(.never)
                                .autocorrectionDisabled()
                                .keyboardType(.URL)
                                .textFieldStyle(.roundedBorder)
                            PasteButton(payloadType: String.self) { strings in
                                if let first = strings.first { linkText = first }
                            }
                            .labelStyle(.iconOnly)
                        }
                        if let url, let platform = Platform(url: url) {
                            Label("Goes to the \(platform.name) tab", systemImage: "checkmark.circle")
                                .font(.footnote).foregroundStyle(.secondary)
                        } else if pasted != nil {
                            Text("Only Instagram, TikTok, YouTube, Facebook and X links can be saved.")
                                .font(.footnote).foregroundStyle(.orange)
                        }
                        if let url, let existing = store.existingReel(for: url) {
                            let name = store.category(id: existing.categoryID)?.name ?? "Unsorted"
                            Label("Duplicate: already saved in \(name). Saving moves it; it's never saved twice.",
                                  systemImage: "exclamationmark.triangle.fill")
                                .font(.footnote).foregroundStyle(.orange)
                        }
                    }

                    VStack(alignment: .leading, spacing: 8) {
                        Text("Note (optional)").font(.headline)
                        TextField("e.g. Easy pasta, 15 min", text: $note)
                            .textFieldStyle(.roundedBorder)
                    }

                    VStack(alignment: .leading, spacing: 8) {
                        Text("\(platform.name) category").font(.headline)
                        CategoryGrid(
                            categories: store.categories(for: platform),
                            selectedID: categoryID,
                            onPick: { categoryID = $0.id },
                            onNew: { showingNewCategory = true }
                        )
                    }
                }
                .padding()
            }
            .navigationTitle("Add link")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    if saving {
                        ProgressView()
                    } else {
                        Button("Save") { Task { await save() } }
                            .disabled(url == nil)
                    }
                }
            }
            .alert("Already saved", isPresented: Binding(get: { duplicateNotice != nil }, set: { if !$0 { duplicateNotice = nil } })) {
                Button("OK") { dismiss() }
            } message: {
                Text(duplicateNotice ?? "")
            }
            .sheet(isPresented: $showingNewCategory) {
                CategoryEditor(title: "New \(platform.name) category") { name, icon, color in
                    categoryID = store.addCategory(name: name, icon: icon, color: color, platform: platform).id
                }
            }
            // A pasted link from another app: drop a category picked from the previous app's list.
            .onChange(of: platform) { _, newPlatform in
                if store.category(id: categoryID)?.platform != newPlatform { categoryID = nil }
            }
        }
    }

    /// Follows a short link first, so a post saved under another link shape is caught as a duplicate.
    @MainActor
    private func save() async {
        guard let url else { return }
        saving = true
        let resolved = ReelLink.hasPostID(url) ? nil : await ReelMetadataFetcher.resolve(url)
        let result = store.save(url: url, resolved: resolved, categoryID: categoryID, note: note)
        saving = false
        // Caption and thumbnail arrive in the background.
        let reelID = result.reel.id
        let link = result.reel.url
        Task { @MainActor in
            if let metadata = await ReelMetadataFetcher.fetch(link) { store.apply(metadata, to: reelID) }
        }
        if result.outcome == .added {
            dismiss()
        } else {
            duplicateNotice = store.message(for: result.outcome, categoryID: categoryID, platform: result.reel.platform)
        }
    }
}

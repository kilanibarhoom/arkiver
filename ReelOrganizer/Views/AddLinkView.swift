import SwiftUI

/// Save a reel by pasting its link (handy when the share sheet isn't an option).
struct AddLinkView: View {
    @EnvironmentObject private var store: ReelStore
    @Environment(\.dismiss) private var dismiss
    @State private var linkText = ""
    @State private var note = ""
    @State private var categoryID: UUID?
    @State private var showingNewCategory = false

    private var url: URL? { ReelLink.firstURL(in: linkText) }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 18) {
                    VStack(alignment: .leading, spacing: 8) {
                        Text("Link").font(.headline)
                        HStack {
                            TextField("https://www.instagram.com/reel/…", text: $linkText)
                                .textInputAutocapitalization(.never)
                                .autocorrectionDisabled()
                                .keyboardType(.URL)
                                .textFieldStyle(.roundedBorder)
                            PasteButton(payloadType: String.self) { strings in
                                if let first = strings.first { linkText = first }
                            }
                            .labelStyle(.iconOnly)
                        }
                        if let url, let existing = store.existingReel(for: url) {
                            let name = store.category(id: existing.categoryID)?.name ?? "Unsorted"
                            Text("Already saved in \(name). Saving will move it.")
                                .font(.footnote).foregroundStyle(.orange)
                        }
                    }

                    VStack(alignment: .leading, spacing: 8) {
                        Text("Note (optional)").font(.headline)
                        TextField("e.g. Easy pasta, 15 min", text: $note)
                            .textFieldStyle(.roundedBorder)
                    }

                    VStack(alignment: .leading, spacing: 8) {
                        Text("Category").font(.headline)
                        CategoryGrid(
                            categories: store.categories,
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
                    Button("Save") {
                        if let url { store.save(url: url, categoryID: categoryID, note: note) }
                        dismiss()
                    }
                    .disabled(url == nil)
                }
            }
            .sheet(isPresented: $showingNewCategory) {
                CategoryEditor(title: "New category") { name, icon, color in
                    categoryID = store.addCategory(name: name, icon: icon, color: color).id
                }
            }
        }
    }
}
